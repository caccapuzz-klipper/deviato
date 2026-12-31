import 'dart:math' as math;

import '../geo/projection.dart';
import '../models/transit.dart';
import '../pipeline/trip_planner.dart';
import '../pipeline/walking_router.dart';
import '../text/display_names.dart';
import 'realtime_overlay.dart';
import 'timetable_data.dart';

/// Modalità oraria della ricerca percorso.
enum QueryTimeMode { departNow, departAt, arriveBy }

/// Parametri per una ricerca su [RaptorRouter].
class RaptorQuery {
  const RaptorQuery({
    required this.origin,
    required this.destination,
    required this.time,
    this.timeMode = QueryTimeMode.departNow,
    this.maxTransfers = 2,
    this.maxWalkMeters = 900.0,
    this.minTransferSeconds = 120,
    this.preferLessWalking = false,
    this.avoidDeviations = false,
  });

  final GeoPoint origin;
  final GeoPoint destination;
  final DateTime time;
  final QueryTimeMode timeMode;

  /// Numero massimo di cambi (default 2 = fino a 3 mezzi).
  final int maxTransfers;
  final double maxWalkMeters;
  final int minTransferSeconds;
  final bool preferLessWalking;
  final bool avoidDeviations;
}

class _RaptorLabel {
  const _RaptorLabel({
    required this.fromStopIdx,
    required this.toStopIdx,
    required this.boardTimeSec,
    required this.alightTimeSec,
    required this.isFootpath,
    this.patternIdx = -1,
    this.tripIdx = -1,
    this.boardStopPos = -1,
    this.alightStopPos = -1,
    this.walkDistanceMeters = 0,
    this.delaySeconds,
    this.isRealtime = false,
  });

  final int fromStopIdx;
  final int toStopIdx;
  final int boardTimeSec;
  final int alightTimeSec;
  final bool isFootpath;
  final int patternIdx;
  final int tripIdx;
  final int boardStopPos;
  final int alightStopPos;
  final double walkDistanceMeters;
  final int? delaySeconds;
  final bool isRealtime;
}

class _ScoredOption {
  const _ScoredOption(this.option, this.departureSec, this.arrivalSec);

  final TripOption option;
  final int departureSec;
  final int arrivalSec;
}

/// Motore RAPTOR (Round-Based Public Transit Router) in Dart puro su
/// [TimetableBundle], [RealtimeDelayOverlay] e [NetworkDeviationsSummary].
class RaptorRouter {
  const RaptorRouter();

  static const _inf = 1 << 29;
  static const _metroAccessPenaltySec = 90;

  List<TripOption> route(
    RaptorQuery query, {
    required TimetableBundle timetable,
    RealtimeDelayOverlay? realtime,
    NetworkDeviationsSummary? deviations,
  }) {
    if (timetable.stops.isEmpty || timetable.patterns.isEmpty) {
      return const [];
    }

    final dayStart = DateTime(
      query.time.year,
      query.time.month,
      query.time.day,
    );
    final serviceMask = ServiceDayMask.forDate(query.time);
    final querySec = query.time.hour * 3600 +
        query.time.minute * 60 +
        query.time.second;

    final originPt = query.origin.meters;
    final destPt = query.destination.meters;
    final directDist = originPt.distanceTo(destPt);

    final originWalks = _nearbyStops(timetable, originPt, query.maxWalkMeters);
    final destWalks = _nearbyStops(timetable, destPt, query.maxWalkMeters);

    final collected = <_ScoredOption>[];

    // Opzione solo a piedi per brevi distanze.
    if (directDist <= 1800) {
      final walkOnly = WalkingRouter.fallback(
        query.origin,
        query.destination,
        directDist,
      );
      final depSec = query.timeMode == QueryTimeMode.arriveBy
          ? querySec - walkOnly.duration.inSeconds
          : querySec;
      final arrSec = depSec + walkOnly.duration.inSeconds;
      collected.add(
        _ScoredOption(
          TripOption(
            id: 'walk-only',
            legs: [
              TripLeg(
                type: TripLegType.walk,
                duration: walkOnly.duration,
                distanceMeters: walkOnly.distanceMeters,
                geometry: walkOnly.points,
              ),
            ],
            totalDuration: walkOnly.duration,
            totalWalkMeters: walkOnly.distanceMeters,
            transfers: 0,
            hasAnyDeviation: false,
            hasSkippedStop: false,
            scoreMinutes: walkOnly.duration.inSeconds / 60.0 +
                (query.preferLessWalking ? 12.0 : 0.0),
            departureTime: dayStart.add(Duration(seconds: depSec)),
            arrivalTime: dayStart.add(Duration(seconds: arrSec)),
          ),
          depSec,
          arrSec,
        ),
      );
    }

    if (originWalks.isNotEmpty && destWalks.isNotEmpty) {
      final List<int> windows;
      if (query.timeMode == QueryTimeMode.arriveBy) {
        windows = [
          for (final offsetMin in [75, 55, 35, 20])
            math.max(0, querySec - offsetMin * 60),
        ];
      } else {
        windows = [
          querySec,
          querySec + 6 * 60,
          querySec + 14 * 60,
        ];
      }

      for (final winDepSec in windows) {
        final passResults = _runSinglePass(
          query: query,
          depSec: winDepSec,
          dayStart: dayStart,
          serviceMask: serviceMask,
          timetable: timetable,
          realtime: realtime,
          deviations: deviations,
          originWalks: originWalks,
          destWalks: destWalks,
        );
        for (final r in passResults) {
          if (query.timeMode == QueryTimeMode.arriveBy &&
              r.arrivalSec > querySec) {
            continue;
          }
          collected.add(r);
        }
      }
    }

    // Raggruppa linee equivalenti (es. 59 / 59/) e deduplica per firma percorso.
    final grouped = _groupEquivalentOptions(collected);
    grouped.sort((a, b) {
      if (query.timeMode == QueryTimeMode.arriveBy) {
        // In "Arriva entro" privilegia partenze più tarde a parità di penalità.
        final sa = a.option.scoreMinutes - (a.departureSec - querySec) / 120.0;
        final sb = b.option.scoreMinutes - (b.departureSec - querySec) / 120.0;
        return sa.compareTo(sb);
      }
      return a.option.scoreMinutes.compareTo(b.option.scoreMinutes);
    });

    final bestBySignature = <String, _ScoredOption>{};
    for (final item in grouped) {
      final opt = item.option;
      final sig = opt.isPureWalk
          ? 'walk-only'
          : opt.transitLegs
              .map(
                (l) =>
                    '${l.line?.routeId}:${l.fromStop?.id}->${l.toStop?.id}',
              )
              .join('|');
      final prev = bestBySignature[sig];
      if (prev == null ||
          opt.scoreMinutes < prev.option.scoreMinutes) {
        bestBySignature[sig] = item;
      }
    }

    final finalList = bestBySignature.values.toList()
      ..sort((a, b) => a.option.scoreMinutes.compareTo(b.option.scoreMinutes));

    return [for (final s in finalList.take(5)) s.option];
  }

  List<_ScoredOption> _runSinglePass({
    required RaptorQuery query,
    required int depSec,
    required DateTime dayStart,
    required int serviceMask,
    required TimetableBundle timetable,
    required RealtimeDelayOverlay? realtime,
    required NetworkDeviationsSummary? deviations,
    required List<({int stopIdx, double distMeters, int walkSec})> originWalks,
    required List<({int stopIdx, double distMeters, int walkSec})> destWalks,
  }) {
    final nStops = timetable.stops.length;
    final maxRounds = query.maxTransfers.clamp(0, 3) + 1;

    final bestArrival = List<int>.filled(nStops, _inf);
    final roundArrival = List.generate(
      maxRounds + 1,
      (_) => List<int>.filled(nStops, _inf),
    );
    final roundLabel = List.generate(
      maxRounds + 1,
      (_) => List<_RaptorLabel?>.filled(nStops, null),
    );
    // Tiene separata la camminata post-corsa nello stesso round.
    final footpathLabel = List.generate(
      maxRounds + 1,
      (_) => List<_RaptorLabel?>.filled(nStops, null),
    );

    var markedStops = <int>{};
    for (final o in originWalks) {
      final stop = timetable.stops[o.stopIdx];
      final walkSec = o.walkSec + (stop.isMetro ? _metroAccessPenaltySec : 0);
      final arr = depSec + walkSec;
      roundArrival[0][o.stopIdx] = arr;
      bestArrival[o.stopIdx] = arr;
      roundLabel[0][o.stopIdx] = _RaptorLabel(
        fromStopIdx: -1,
        toStopIdx: o.stopIdx,
        boardTimeSec: depSec,
        alightTimeSec: arr,
        isFootpath: true,
        walkDistanceMeters: o.distMeters,
      );
      markedStops.add(o.stopIdx);
    }

    for (var k = 1; k <= maxRounds; k++) {
      if (markedStops.isEmpty) break;
      final markedNext = <int>{};

      // Per ciascun pattern toccato, trova la prima posizione marcata.
      final patternStartPos = <int, int>{};
      for (final sIdx in markedStops) {
        for (final entry in timetable.patternsByStop[sIdx]) {
          final prev = patternStartPos[entry.patternIdx];
          if (prev == null || entry.stopPos < prev) {
            patternStartPos[entry.patternIdx] = entry.stopPos;
          }
        }
      }

      for (final entry in patternStartPos.entries) {
        final patternIdx = entry.key;
        final startPos = entry.value;
        final pattern = timetable.patterns[patternIdx];
        if (pattern.trips.isEmpty) continue;

        var currentTripIdx = -1;
        var boardStopPos = -1;
        var boardTimeSec = 0;
        int? boardDelaySec;
        var boardIsRt = false;

        for (var pos = startPos; pos < pattern.stopIndices.length; pos++) {
          final stopIdx = pattern.stopIndices[pos];
          final stop = timetable.stops[stopIdx];
          final blocked =
              deviations?.isStopBlocked(pattern.routeId, stop.id) ?? false;

          // 1. Discesa alla fermata corrente se siamo già a bordo di una corsa.
          if (currentTripIdx >= 0 && !blocked && pos > boardStopPos) {
            final trip = pattern.trips[currentTripIdx];
            final delay = realtime?.delaySecondsFor(
              pattern: pattern,
              trip: trip,
              stopId: stop.id,
            );
            final effArr = trip.arrivalMinutes[pos] * 60 + (delay ?? 0);
            if (effArr >= boardTimeSec && effArr < bestArrival[stopIdx]) {
              roundArrival[k][stopIdx] = effArr;
              bestArrival[stopIdx] = effArr;
              roundLabel[k][stopIdx] = _RaptorLabel(
                fromStopIdx: pattern.stopIndices[boardStopPos],
                toStopIdx: stopIdx,
                boardTimeSec: boardTimeSec,
                alightTimeSec: effArr,
                isFootpath: false,
                patternIdx: patternIdx,
                tripIdx: currentTripIdx,
                boardStopPos: boardStopPos,
                alightStopPos: pos,
                delaySeconds: boardDelaySec ?? delay,
                isRealtime: !pattern.isMetro && (boardIsRt || delay != null),
              );
              markedNext.add(stopIdx);
            }
          }

          // 2. Salita / cambio su corsa più veloce dal round precedente.
          final prevArr = roundArrival[k - 1][stopIdx];
          if (!blocked && prevArr < _inf) {
            final transferBuffer = k == 1 ? 0 : query.minTransferSeconds;
            final neededDep = prevArr + transferBuffer;
            final found = _findEarliestTrip(
              pattern: pattern,
              stopPos: pos,
              stopId: stop.id,
              minDepartureSec: neededDep,
              queryDate: dayStart,
              calendarStart: timetable.calendarStartDate,
              realtime: realtime,
            );
            if (found != null &&
                (currentTripIdx < 0 || found.tripIdx < currentTripIdx)) {
              currentTripIdx = found.tripIdx;
              boardStopPos = pos;
              boardTimeSec = found.effectiveDepSec;
              boardDelaySec = found.delaySec;
              boardIsRt = !pattern.isMetro && found.delaySec != null;
            }
          }
        }
      }

      // 3. Rilassamento footpaths tra fermate vicine (<= 400 m).
      for (final sIdx in markedNext.toList(growable: false)) {
        final arrAtS = roundArrival[k][sIdx];
        if (arrAtS >= _inf) continue;
        for (final fp in timetable.footpaths[sIdx]) {
          final arrDest = arrAtS + fp.walkSeconds;
          if (arrDest < bestArrival[fp.toStopIndex]) {
            bestArrival[fp.toStopIndex] = arrDest;
            roundArrival[k][fp.toStopIndex] = arrDest;
            footpathLabel[k][fp.toStopIndex] = _RaptorLabel(
              fromStopIdx: sIdx,
              toStopIdx: fp.toStopIndex,
              boardTimeSec: arrAtS,
              alightTimeSec: arrDest,
              isFootpath: true,
              walkDistanceMeters: fp.distanceMeters,
            );
            markedNext.add(fp.toStopIndex);
          }
        }
      }

      markedStops = markedNext;
    }

    // Estrazione itinerari verso la destinazione.
    final results = <_ScoredOption>[];
    for (final d in destWalks) {
      final stop = timetable.stops[d.stopIdx];
      final exitWalkSec = d.walkSec + (stop.isMetro ? _metroAccessPenaltySec : 0);

      for (var k = 1; k <= maxRounds; k++) {
        if (roundArrival[k][d.stopIdx] >= _inf) continue;
        final built = _reconstruct(
          query: query,
          targetRound: k,
          targetStopIdx: d.stopIdx,
          exitWalkDist: d.distMeters,
          exitWalkSec: exitWalkSec,
          dayStart: dayStart,
          serviceMask: serviceMask,
          timetable: timetable,
          deviations: deviations,
          roundLabel: roundLabel,
          footpathLabel: footpathLabel,
        );
        if (built != null) results.add(built);
      }
    }
    return results;
  }

  ({int tripIdx, int effectiveDepSec, int? delaySec})? _findEarliestTrip({
    required TimetablePattern pattern,
    required int stopPos,
    required String stopId,
    required int minDepartureSec,
    required DateTime queryDate,
    required DateTime? calendarStart,
    required RealtimeDelayOverlay? realtime,
  }) {
    final trips = pattern.trips;
    if (trips.isEmpty) return null;

    // Ricerca binaria con margine di 10 min per assorbire eventuali anticipi/ritardi RT.
    final minScheduledSec = minDepartureSec - 600;
    var lo = 0;
    var hi = trips.length - 1;
    var startIdx = trips.length;

    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final schedSec = trips[mid].departureMinutes[stopPos] * 60;
      if (schedSec >= minScheduledSec) {
        startIdx = mid;
        hi = mid - 1;
      } else {
        lo = mid + 1;
      }
    }

    for (var i = startIdx; i < trips.length; i++) {
      final trip = trips[i];
      if (!trip.runsOnDate(queryDate, calendarStart)) continue;
      if (realtime != null && realtime.isCancelled(pattern, trip)) continue;
      final delay = realtime?.delaySecondsFor(
        pattern: pattern,
        trip: trip,
        stopId: stopId,
      );
      final effDep = trip.departureMinutes[stopPos] * 60 + (delay ?? 0);
      if (effDep >= minDepartureSec) {
        return (tripIdx: i, effectiveDepSec: effDep, delaySec: delay);
      }
    }
    return null;
  }

  _ScoredOption? _reconstruct({
    required RaptorQuery query,
    required int targetRound,
    required int targetStopIdx,
    required double exitWalkDist,
    required int exitWalkSec,
    required DateTime dayStart,
    required int serviceMask,
    required TimetableBundle timetable,
    required NetworkDeviationsSummary? deviations,
    required List<List<_RaptorLabel?>> roundLabel,
    required List<List<_RaptorLabel?>> footpathLabel,
  }) {
    final chain = <_RaptorLabel>[];
    var curStop = targetStopIdx;
    var curRound = targetRound;

    while (curRound >= 0) {
      // Prima eventuale footpath post-corsa nello stesso round.
      final fp = footpathLabel[curRound][curStop];
      if (fp != null) {
        chain.add(fp);
        curStop = fp.fromStopIdx;
      }
      final lbl = roundLabel[curRound][curStop];
      if (lbl == null) return null;
      chain.add(lbl);
      if (curRound == 0) break;
      curStop = lbl.fromStopIdx;
      curRound--;
    }

    final forward = chain.reversed.toList(growable: false);
    if (forward.isEmpty) return null;

    final legs = <TripLeg>[];
    var totalWalkMeters = 0.0;
    var hasAnyDeviation = false;
    var hasSkippedStop = false;
    var transitCount = 0;

    final initialWalkSec = forward.first.isFootpath
        ? (forward.first.alightTimeSec - forward.first.boardTimeSec)
        : 0;
    final firstTransitDepSec = forward
        .firstWhere((l) => !l.isFootpath, orElse: () => forward.first)
        .boardTimeSec;
    final firstDepSec = math.max(
      forward.first.boardTimeSec,
      firstTransitDepSec - initialWalkSec,
    );
    final finalArrSec = forward.last.alightTimeSec + exitWalkSec;

    for (var i = 0; i < forward.length; i++) {
      final lbl = forward[i];
      if (lbl.isFootpath) {
        // Salta micro-camminate da 0m in uscita da sola origine se trascurabili,
        // ma includi camminata iniziale se >= 25m o se precede un bus.
        final fromPt = lbl.fromStopIdx >= 0
            ? timetable.stops[lbl.fromStopIdx].position
            : query.origin;
        final toPt = timetable.stops[lbl.toStopIdx].position;
        final secs = math.max(15, lbl.alightTimeSec - lbl.boardTimeSec);
        if (lbl.walkDistanceMeters >= 20) {
          legs.add(
            TripLeg(
              type: TripLegType.walk,
              duration: Duration(seconds: secs),
              distanceMeters: lbl.walkDistanceMeters,
              geometry: [fromPt, toPt],
              fromStop: lbl.fromStopIdx >= 0
                  ? timetable.stops[lbl.fromStopIdx].toTransitStop()
                  : null,
              toStop: timetable.stops[lbl.toStopIdx].toTransitStop(),
            ),
          );
          totalWalkMeters += lbl.walkDistanceMeters;
        }
      } else {
        transitCount++;
        final pattern = timetable.patterns[lbl.patternIdx];
        final line = pattern.toTransitLine();
        final intermediate = [
          for (var p = lbl.boardStopPos; p <= lbl.alightStopPos; p++)
            timetable.stops[pattern.stopIndices[p]].toTransitStop(),
        ];
        final rideSecs = math.max(60, lbl.alightTimeSec - lbl.boardTimeSec);

        // Attesa alla fermata dalla tappa precedente (cammino o discesa precedente).
        final prevAlight = i > 0 ? forward[i - 1].alightTimeSec : lbl.boardTimeSec;
        final waitSecs = math.max(0, lbl.boardTimeSec - prevAlight);

        final devSummary = deviations?.byRoute[pattern.routeId];
        final legHasDev = devSummary?.hasActiveDeviation ?? false;
        if (legHasDev) hasAnyDeviation = true;

        final freqMin = _computeFrequencyMinutes(
          pattern: pattern,
          stopPos: lbl.boardStopPos,
          boardTimeSec: lbl.boardTimeSec,
          queryDate: dayStart,
          calendarStart: timetable.calendarStartDate,
        );

        final depTime = dayStart.add(Duration(seconds: lbl.boardTimeSec));
        final arrTime = dayStart.add(Duration(seconds: lbl.alightTimeSec));
        final depLabel =
            '${depTime.hour.toString().padLeft(2, "0")}:${depTime.minute.toString().padLeft(2, "0")}';

        legs.add(
          TripLeg(
            type: TripLegType.transit,
            duration: Duration(seconds: rideSecs + waitSecs),
            distanceMeters: _polylineMeters(intermediate),
            geometry: [for (final s in intermediate) s.position],
            fromStop: intermediate.first,
            toStop: intermediate.last,
            line: line,
            alternativeLines: [line],
            directionId: pattern.directionId,
            headsign: DisplayNames.direction(
              pattern.headsign,
              longName: pattern.longName,
            ),
            waitDuration: Duration(seconds: waitSecs),
            isRealtime: lbl.isRealtime,
            hasDeviation: legHasDev,
            isSkippedStopWarning: false,
            departureTimeLabel: depLabel,
            frequencyMinutes: freqMin,
            intermediateStops: intermediate,
            scheduledDeparture: depTime,
            scheduledArrival: arrTime,
            realtimeDelaySeconds: lbl.delaySeconds,
            isMetroStatic: pattern.isMetro,
          ),
        );
      }
    }

    // Camminata finale dall'ultima fermata a destinazione.
    if (exitWalkDist >= 20) {
      final lastStop = timetable.stops[targetStopIdx].toTransitStop();
      legs.add(
        TripLeg(
          type: TripLegType.walk,
          duration: Duration(seconds: exitWalkSec),
          distanceMeters: exitWalkDist,
          geometry: [lastStop.position, query.destination],
          fromStop: lastStop,
        ),
      );
      totalWalkMeters += exitWalkDist;
    }

    if (transitCount == 0) return null;

    final totalDuration = Duration(seconds: math.max(60, finalArrSec - firstDepSec));
    final transfers = math.max(0, transitCount - 1);

    // Punteggio multi-criterio (durata + penalità cambi/cammino/deviazioni).
    var penaltyMin = transfers * 4.0;
    if (hasAnyDeviation) {
      penaltyMin += query.avoidDeviations ? 12.0 : 3.5;
    }
    if (query.preferLessWalking) {
      penaltyMin += totalWalkMeters / 40.0;
    }
    // Penalità attesa iniziale rispetto all'ora della query.
    final waitFromQueryMin =
        math.max(0.0, (firstDepSec - (query.time.hour * 3600 + query.time.minute * 60)) / 60.0);
    final score = totalDuration.inSeconds / 60.0 +
        (query.timeMode == QueryTimeMode.arriveBy ? 0.0 : waitFromQueryMin * 0.4) +
        penaltyMin;

    final primaryFreq = legs
        .where((l) => l.type == TripLegType.transit && l.frequencyMinutes != null)
        .map((l) => l.frequencyMinutes!)
        .firstOrNull;

    final id = legs
        .where((l) => l.type == TripLegType.transit)
        .map((l) => '${l.line?.routeId}:${l.fromStop?.id}->${l.toStop?.id}')
        .join('|');

    return _ScoredOption(
      TripOption(
        id: '$id@$firstDepSec',
        legs: legs,
        totalDuration: totalDuration,
        totalWalkMeters: totalWalkMeters,
        transfers: transfers,
        hasAnyDeviation: hasAnyDeviation,
        hasSkippedStop: hasSkippedStop,
        scoreMinutes: score,
        departureTime: dayStart.add(Duration(seconds: firstDepSec)),
        arrivalTime: dayStart.add(Duration(seconds: finalArrSec)),
        primaryFrequencyMinutes: primaryFreq,
      ),
      firstDepSec,
      finalArrSec,
    );
  }

  /// Raggruppa opzioni equivalenti (es. 59 / 59/) con stesse fermate di
  /// salita/discesa e orari simili, fondendo i badge delle linee alternative.
  List<_ScoredOption> _groupEquivalentOptions(List<_ScoredOption> items) {
    final grouped = <String, _ScoredOption>{};
    for (final item in items) {
      final opt = item.option;
      if (opt.isPureWalk) {
        grouped[opt.id] = item;
        continue;
      }
      final tLegs = opt.transitLegs;
      final corridorKey = [
        for (final l in tLegs) '${l.fromStop?.id}->${l.toStop?.id}',
        '${item.arrivalSec ~/ 300}', // stessa fascia di arrivo a destinazione (5 min)
      ].join('|');

      final existing = grouped[corridorKey];
      if (existing == null) {
        grouped[corridorKey] = item;
        continue;
      }

      // Se hanno lo stesso numero di tratte transit, unisci i badge delle linee alternative.
      final exTransit = existing.option.transitLegs;
      if (exTransit.length != tLegs.length) {
        if (opt.scoreMinutes < existing.option.scoreMinutes) {
          grouped[corridorKey] = item;
        }
        continue;
      }

      final base = opt.scoreMinutes < existing.option.scoreMinutes ? item : existing;
      final other = identical(base, item) ? existing : item;

      final mergedLegs = <TripLeg>[];
      var otherIdx = 0;
      final otherTransit = other.option.transitLegs;
      for (final leg in base.option.legs) {
        if (leg.type != TripLegType.transit) {
          mergedLegs.add(leg);
          continue;
        }
        final altList = [...leg.alternativeLines];
        if (otherIdx < otherTransit.length) {
          for (final l in otherTransit[otherIdx].alternativeLines) {
            if (!altList.any((x) => x.routeId == l.routeId)) {
              altList.add(l);
            }
          }
        }
        otherIdx++;
        mergedLegs.add(leg.copyWith(alternativeLines: altList));
      }

      grouped[corridorKey] = _ScoredOption(
        TripOption(
          id: base.option.id,
          legs: mergedLegs,
          totalDuration: base.option.totalDuration,
          totalWalkMeters: base.option.totalWalkMeters,
          transfers: base.option.transfers,
          hasAnyDeviation: base.option.hasAnyDeviation,
          hasSkippedStop: base.option.hasSkippedStop,
          scoreMinutes: base.option.scoreMinutes,
          departureTime: base.option.departureTime,
          arrivalTime: base.option.arrivalTime,
          primaryFrequencyMinutes: base.option.primaryFrequencyMinutes,
        ),
        base.departureSec,
        base.arrivalSec,
      );
    }
    return grouped.values.toList(growable: false);
  }

  int? _computeFrequencyMinutes({
    required TimetablePattern pattern,
    required int stopPos,
    required int boardTimeSec,
    required DateTime queryDate,
    required DateTime? calendarStart,
  }) {
    final minWin = boardTimeSec - 35 * 60;
    final maxWin = boardTimeSec + 35 * 60;
    final times = <int>[];
    for (final t in pattern.trips) {
      if (!t.runsOnDate(queryDate, calendarStart)) continue;
      final dep = t.departureMinutes[stopPos] * 60;
      if (dep >= minWin && dep <= maxWin) {
        times.add(dep);
      }
    }
    if (times.length < 2) return null;
    times.sort();
    var sum = 0;
    var count = 0;
    for (var i = 1; i < times.length; i++) {
      final diff = times[i] - times[i - 1];
      if (diff >= 60 && diff <= 3600) {
        sum += diff;
        count++;
      }
    }
    if (count == 0) return null;
    return (sum / count / 60.0).round().clamp(1, 90);
  }

  List<({int stopIdx, double distMeters, int walkSec})> _nearbyStops(
    TimetableBundle timetable,
    Point targetPt,
    double maxWalkMeters,
  ) {
    final metroStops = <({int stopIdx, double distMeters, int walkSec})>[];
    final surfaceStops = <({int stopIdx, double distMeters, int walkSec})>[];
    final metroMax = math.max(maxWalkMeters, 1200.0);
    for (final s in timetable.stops) {
      final d = s.position.meters.distanceTo(targetPt);
      final effectiveMax = s.isMetro ? metroMax : maxWalkMeters;
      if (d <= effectiveMax) {
        final walkSec = (d / WalkingRouter.walkingSpeedMetersPerSec)
            .round()
            .clamp(15, 3600);
        final entry = (stopIdx: s.index, distMeters: d, walkSec: walkSec);
        if (s.isMetro) {
          metroStops.add(entry);
        } else {
          surfaceStops.add(entry);
        }
      }
    }
    metroStops.sort((a, b) => a.distMeters.compareTo(b.distMeters));
    surfaceStops.sort((a, b) => a.distMeters.compareTo(b.distMeters));
    final cappedSurface =
        surfaceStops.length <= 25 ? surfaceStops : surfaceStops.sublist(0, 25);
    final combined = [...metroStops, ...cappedSurface];
    combined.sort((a, b) => a.distMeters.compareTo(b.distMeters));
    return combined;
  }

  static double _polylineMeters(List<TransitStop> stops) {
    var total = 0.0;
    for (var i = 1; i < stops.length; i++) {
      total += stops[i - 1].position.meters.distanceTo(stops[i].position.meters);
    }
    return math.max(100.0, total);
  }
}
