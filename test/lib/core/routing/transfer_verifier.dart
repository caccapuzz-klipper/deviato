import 'dart:math' as math;

import '../models/transit.dart';
import '../pipeline/trip_planner.dart';
import '../sources/trip_updates_gtt.dart';

/// Stato di affidabilità della coincidenza alla fermata di cambio.
enum TransferStatus {
  /// Margine >= 3 minuti rispetto all'orario di arrivo stimato alla fermata.
  comfortable,

  /// Coincidenza stretta (margine 1–2 minuti).
  tight,

  /// Corsa prevista persa o non trovata; agganciato il prossimo passaggio utile se disponibile.
  missed,

  /// Metro M1: orario solo programmato da GTFS statico (API GTT non fornisce GPS).
  scheduledOnly,
}

/// Esito del controllo coincidenza sulla palina di scambio.
class TransferConnectionCheck {
  const TransferConnectionCheck({
    required this.transferStop,
    required this.lineName,
    required this.estimatedArrivalAtTransfer,
    required this.status,
    required this.checkedAt,
    this.matchedDeparture,
    this.departureLabel,
    this.marginMinutes,
    this.isRealtime = false,
  });

  final TransitStop transferStop;
  final String lineName;
  final DateTime estimatedArrivalAtTransfer;
  final DateTime? matchedDeparture;
  final String? departureLabel;
  final int? marginMinutes;
  final bool isRealtime;
  final TransferStatus status;
  final DateTime checkedAt;
}

/// Verifica alla palina di scambio gli orari reali dei mezzi di coincidenza
/// (1° e 2° cambio), mantenendo gli orari statici per la Metro M1.
class TransferConnectionVerifier {
  const TransferConnectionVerifier();

  Future<TripOption> verifyOption(
    TripOption option, {
    required TripUpdatesGttSource tripUpdates,
    Map<String, ArriviFermata?>? cache,
    DateTime? now,
    int minTransferMinutes = 2,
  }) async {
    if (option.transfers == 0 || option.transitLegs.length < 2) {
      return option;
    }

    final refNow = now ?? DateTime.now();
    final arriviCache = cache ?? <String, ArriviFermata?>{};
    final startTime = option.departureTime ?? refNow;
    var cursorTime = startTime;

    final updatedLegs = <TripLeg>[];
    var transitIndex = 0;

    for (final leg in option.legs) {
      if (leg.type == TripLegType.walk) {
        updatedLegs.add(leg);
        cursorTime = cursorTime.add(leg.duration);
        continue;
      }

      if (transitIndex == 0) {
        transitIndex++;
        final legWait = leg.waitDuration ?? Duration.zero;
        final dep = leg.scheduledDeparture ??
            (cursorTime.add(legWait));
        final effectiveDep = dep.isBefore(cursorTime) ? cursorTime : dep;
        final Duration rideDur;
        if (leg.scheduledDeparture != null &&
            leg.scheduledArrival != null &&
            leg.scheduledArrival!.isAfter(leg.scheduledDeparture!)) {
          rideDur = leg.scheduledArrival!.difference(leg.scheduledDeparture!);
        } else if (leg.duration > legWait) {
          rideDur = leg.duration - legWait;
        } else {
          // Velocità urbana prudenziale (~15 km/h = 4.2 m/s), minimo 3 min.
          rideDur = Duration(
            seconds: math.max(180, (leg.distanceMeters / 4.2).round()),
          );
        }
        final arr = effectiveDep.add(rideDur);
        updatedLegs.add(
          leg.copyWith(
            scheduledDeparture: effectiveDep,
            scheduledArrival: arr,
          ),
        );
        cursorTime = arr;
        continue;
      }

      transitIndex++;
      // Tratta di cambio (1° o 2° cambio): cursorTime è l'arrivo stimato alla palina di cambio.
      final estimatedArrival = cursorTime;
      final wait = leg.waitDuration ?? Duration.zero;
      final rideDuration = leg.duration > wait
          ? leg.duration - wait
          : leg.duration;

      if (leg.isMetroStatic) {
        final dep = leg.scheduledDeparture ??
            estimatedArrival.add(wait.inSeconds > 0
                ? wait
                : Duration(minutes: minTransferMinutes));
        final arr = dep.add(rideDuration);
        final margin = dep.difference(estimatedArrival).inMinutes;
        final check = TransferConnectionCheck(
          transferStop: leg.fromStop!,
          lineName: leg.line?.shortName ?? 'M1',
          estimatedArrivalAtTransfer: estimatedArrival,
          matchedDeparture: dep,
          departureLabel: leg.departureTimeLabel ?? _hhmm(dep),
          marginMinutes: margin,
          isRealtime: false,
          status: TransferStatus.scheduledOnly,
          checkedAt: refNow,
        );
        updatedLegs.add(
          leg.copyWith(
            scheduledDeparture: dep,
            scheduledArrival: arr,
            transferCheck: check,
          ),
        );
        cursorTime = arr;
        continue;
      }

      final stop = leg.fromStop;
      final line = leg.line;
      if (stop == null || line == null || stop.code == null || stop.code!.isEmpty) {
        updatedLegs.add(leg);
        cursorTime = leg.scheduledArrival ?? estimatedArrival.add(leg.duration);
        continue;
      }

      final arrivi = await _fetchPalinaCached(
        stopCode: stop.code!,
        stopId: stop.id,
        tripUpdates: tripUpdates,
        cache: arriviCache,
      );

      if (arrivi == null) {
        updatedLegs.add(leg);
        cursorTime = leg.scheduledArrival ?? estimatedArrival.add(leg.duration);
        continue;
      }

      final match = _findBestDeparture(
        arrivi: arrivi,
        leg: leg,
        earliestBoardTime:
            estimatedArrival.add(Duration(minutes: minTransferMinutes)),
        refNow: refNow,
      );

      if (match == null) {
        final check = TransferConnectionCheck(
          transferStop: stop,
          lineName: line.shortName,
          estimatedArrivalAtTransfer: estimatedArrival,
          matchedDeparture: null,
          departureLabel: null,
          marginMinutes: null,
          isRealtime: false,
          status: TransferStatus.missed,
          checkedAt: refNow,
        );
        updatedLegs.add(leg.copyWith(transferCheck: check));
        cursorTime = leg.scheduledArrival ?? estimatedArrival.add(leg.duration);
        continue;
      }

      final matchedDep = match.departure;
      final margin = matchedDep.difference(estimatedArrival).inMinutes;
      final plannedDep = leg.scheduledDeparture;
      final missedPlanned = plannedDep != null &&
          matchedDep.isAfter(plannedDep.add(const Duration(minutes: 2)));

      final TransferStatus status;
      if (missedPlanned) {
        status = TransferStatus.missed;
      } else if (margin <= 2) {
        status = TransferStatus.tight;
      } else {
        status = TransferStatus.comfortable;
      }

      final newWait = matchedDep.isAfter(estimatedArrival)
          ? matchedDep.difference(estimatedArrival)
          : Duration.zero;
      final newArr = matchedDep.add(rideDuration);

      final check = TransferConnectionCheck(
        transferStop: stop,
        lineName: match.matchedLineName,
        estimatedArrivalAtTransfer: estimatedArrival,
        matchedDeparture: matchedDep,
        departureLabel: _hhmm(matchedDep),
        marginMinutes: margin,
        isRealtime: match.isRealtime,
        status: status,
        checkedAt: refNow,
      );

      updatedLegs.add(
        leg.copyWith(
          waitDuration: newWait,
          duration: newWait + rideDuration,
          isRealtime: match.isRealtime,
          departureTimeLabel: _hhmm(matchedDep),
          scheduledDeparture: matchedDep,
          scheduledArrival: newArr,
          transferCheck: check,
        ),
      );
      cursorTime = newArr;
    }

    final finalArrival = cursorTime;
    final totalDuration = Duration(
      seconds: math.max(60, finalArrival.difference(startTime).inSeconds),
    );

    return TripOption(
      id: option.id,
      legs: updatedLegs,
      totalDuration: totalDuration,
      totalWalkMeters: option.totalWalkMeters,
      transfers: option.transfers,
      hasAnyDeviation: option.hasAnyDeviation,
      hasSkippedStop: option.hasSkippedStop,
      scoreMinutes: option.scoreMinutes,
      departureTime: option.departureTime ?? startTime,
      arrivalTime: finalArrival,
      primaryFrequencyMinutes: option.primaryFrequencyMinutes,
    );
  }

  /// Verifica durante la guida live il prossimo cambio imminente dopo [currentLegIndex].
  Future<TransferConnectionCheck?> verifyNextTransfer({
    required TripOption option,
    required int currentLegIndex,
    required TripUpdatesGttSource tripUpdates,
    DateTime? now,
    int minTransferMinutes = 2,
  }) async {
    final refNow = now ?? DateTime.now();
    final legs = option.legs;
    if (currentLegIndex < 0 || currentLegIndex >= legs.length) return null;

    var cursor = refNow;
    for (var i = currentLegIndex; i < legs.length; i++) {
      final leg = legs[i];
      if (i > currentLegIndex && leg.type == TripLegType.transit) {
        if (leg.isMetroStatic) {
          final dep = leg.scheduledDeparture ??
              cursor.add(Duration(minutes: minTransferMinutes));
          return TransferConnectionCheck(
            transferStop: leg.fromStop!,
            lineName: leg.line?.shortName ?? 'M1',
            estimatedArrivalAtTransfer: cursor,
            matchedDeparture: dep,
            departureLabel: leg.departureTimeLabel ?? _hhmm(dep),
            marginMinutes: dep.difference(cursor).inMinutes,
            isRealtime: false,
            status: TransferStatus.scheduledOnly,
            checkedAt: refNow,
          );
        }
        final stop = leg.fromStop;
        final line = leg.line;
        if (stop == null || line == null || stop.code == null || stop.code!.isEmpty) {
          return null;
        }
        final arrivi = await _fetchPalinaCached(
          stopCode: stop.code!,
          stopId: stop.id,
          tripUpdates: tripUpdates,
          cache: {},
        );
        if (arrivi == null) return null;

        final earliest = cursor.add(Duration(minutes: minTransferMinutes));
        final match = _findBestDeparture(
          arrivi: arrivi,
          leg: leg,
          earliestBoardTime: earliest,
          refNow: refNow,
        );
        if (match == null) {
          return TransferConnectionCheck(
            transferStop: stop,
            lineName: line.shortName,
            estimatedArrivalAtTransfer: cursor,
            status: TransferStatus.missed,
            checkedAt: refNow,
          );
        }
        final margin = match.departure.difference(cursor).inMinutes;
        final planned = leg.scheduledDeparture;
        final missed = planned != null &&
            match.departure.isAfter(planned.add(const Duration(minutes: 2)));
        return TransferConnectionCheck(
          transferStop: stop,
          lineName: match.matchedLineName,
          estimatedArrivalAtTransfer: cursor,
          matchedDeparture: match.departure,
          departureLabel: _hhmm(match.departure),
          marginMinutes: margin,
          isRealtime: match.isRealtime,
          status: missed
              ? TransferStatus.missed
              : (margin <= 2 ? TransferStatus.tight : TransferStatus.comfortable),
          checkedAt: refNow,
        );
      }

      if (leg.type == TripLegType.transit && leg.scheduledArrival != null &&
          leg.scheduledArrival!.isAfter(cursor)) {
        cursor = leg.scheduledArrival!;
      } else {
        cursor = cursor.add(leg.duration);
      }
    }
    return null;
  }

  Future<ArriviFermata?> _fetchPalinaCached({
    required String stopCode,
    required String stopId,
    required TripUpdatesGttSource tripUpdates,
    required Map<String, ArriviFermata?> cache,
  }) async {
    if (cache.containsKey(stopCode)) return cache[stopCode];
    try {
      final res =
          await tripUpdates.fetchArriviPalina(stopCode, stopId: stopId);
      cache[stopCode] = res;
      return res;
    } on Object {
      cache[stopCode] = null;
      return null;
    }
  }

  ({DateTime departure, bool isRealtime, String matchedLineName})?
      _findBestDeparture({
    required ArriviFermata arrivi,
    required TripLeg leg,
    required DateTime earliestBoardTime,
    required DateTime refNow,
  }) {
    final targetLines = <String>{
      if (leg.line != null) leg.line!.shortName.toUpperCase(),
      if (leg.line != null) leg.line!.routeId.toUpperCase(),
      for (final alt in leg.alternativeLines) ...[
        alt.shortName.toUpperCase(),
        alt.routeId.toUpperCase(),
      ],
    };

    DateTime? bestDep;
    var bestRt = false;
    var bestName = leg.line?.shortName ?? '';

    for (final linea in arrivi.linee) {
      final matchesLine = targetLines.contains(linea.linea.toUpperCase()) ||
          (linea.lineaAlias != null &&
              targetLines.contains(linea.lineaAlias!.toUpperCase()));
      if (!matchesLine) continue;

      for (final p in linea.passaggi) {
        final dep = _resolveOrario(p.orario, refNow);
        if (dep == null) continue;
        if (dep.isBefore(earliestBoardTime)) continue;
        if (bestDep == null ||
            dep.isBefore(bestDep) ||
            (dep.isAtSameMomentAs(bestDep) && p.isRealtime && !bestRt)) {
          bestDep = dep;
          bestRt = p.isRealtime;
          bestName = linea.linea;
        }
      }
    }

    if (bestDep == null) return null;
    return (departure: bestDep, isRealtime: bestRt, matchedLineName: bestName);
  }

  static DateTime? _resolveOrario(String orario, DateTime ref) {
    final parts = orario.split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return null;
    var d = DateTime(ref.year, ref.month, ref.day, h, m);
    if (d.isBefore(ref.subtract(const Duration(hours: 2)))) {
      d = d.add(const Duration(days: 1));
    }
    return d;
  }

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, "0")}:${t.minute.toString().padLeft(2, "0")}';
}
