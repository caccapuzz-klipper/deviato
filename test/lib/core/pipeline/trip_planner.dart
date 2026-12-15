import 'dart:math' as math;

import '../deviation_service.dart';
import '../geo/geometry.dart';
import '../geo/projection.dart';
import '../models/transit.dart';
import '../routing/raptor_router.dart';
import '../routing/realtime_overlay.dart';
import '../routing/timetable_data.dart';
import '../routing/transfer_verifier.dart';
import '../sources/trip_updates_gtt.dart';
import '../text/display_names.dart';
import 'stop_impact.dart';
import 'stop_search.dart';
import 'walking_router.dart';

/// Tipo di tratta in un itinerario calcolato.
enum TripLegType { walk, transit }

/// Singola tratta (a piedi o su mezzo GTT) di un'opzione di viaggio.
class TripLeg {
  const TripLeg({
    required this.type,
    required this.duration,
    required this.distanceMeters,
    required this.geometry,
    this.fromStop,
    this.toStop,
    this.line,
    this.alternativeLines = const [],
    this.directionId,
    this.headsign,
    this.waitDuration,
    this.isRealtime = false,
    this.hasDeviation = false,
    this.isSkippedStopWarning = false,
    this.departureTimeLabel,
    this.frequencyMinutes,
    this.intermediateStops = const [],
    this.scheduledDeparture,
    this.scheduledArrival,
    this.realtimeDelaySeconds,
    this.isMetroStatic = false,
    this.transferCheck,
  });

  final TripLegType type;
  final Duration duration;
  final double distanceMeters;
  final List<GeoPoint> geometry;
  final TransitStop? fromStop;
  final TransitStop? toStop;
  final TransitLine? line;
  final List<TransitLine> alternativeLines;
  final int? directionId;
  final String? headsign;
  final Duration? waitDuration;
  final bool isRealtime;
  final bool hasDeviation;
  final bool isSkippedStopWarning;
  final String? departureTimeLabel;
  final int? frequencyMinutes;
  final List<TransitStop> intermediateStops;
  final DateTime? scheduledDeparture;
  final DateTime? scheduledArrival;
  final int? realtimeDelaySeconds;
  final bool isMetroStatic;
  final TransferConnectionCheck? transferCheck;

  TripLeg copyWith({
    Duration? duration,
    double? distanceMeters,
    List<GeoPoint>? geometry,
    List<TransitLine>? alternativeLines,
    Duration? waitDuration,
    bool? isRealtime,
    String? departureTimeLabel,
    DateTime? scheduledDeparture,
    DateTime? scheduledArrival,
    TransferConnectionCheck? transferCheck,
  }) =>
      TripLeg(
        type: type,
        duration: duration ?? this.duration,
        distanceMeters: distanceMeters ?? this.distanceMeters,
        geometry: geometry ?? this.geometry,
        fromStop: fromStop,
        toStop: toStop,
        line: line,
        alternativeLines: alternativeLines ?? this.alternativeLines,
        directionId: directionId,
        headsign: headsign,
        waitDuration: waitDuration ?? this.waitDuration,
        isRealtime: isRealtime ?? this.isRealtime,
        hasDeviation: hasDeviation,
        isSkippedStopWarning: isSkippedStopWarning,
        departureTimeLabel: departureTimeLabel ?? this.departureTimeLabel,
        frequencyMinutes: frequencyMinutes,
        intermediateStops: intermediateStops,
        scheduledDeparture: scheduledDeparture ?? this.scheduledDeparture,
        scheduledArrival: scheduledArrival ?? this.scheduledArrival,
        realtimeDelaySeconds: realtimeDelaySeconds,
        isMetroStatic: isMetroStatic,
        transferCheck: transferCheck ?? this.transferCheck,
      );
}

/// Itinerario completo da origine a destinazione.
class TripOption {
  const TripOption({
    required this.id,
    required this.legs,
    required this.totalDuration,
    required this.totalWalkMeters,
    required this.transfers,
    required this.hasAnyDeviation,
    required this.hasSkippedStop,
    required this.scoreMinutes,
    this.departureTime,
    this.arrivalTime,
    this.primaryFrequencyMinutes,
  });

  final String id;
  final List<TripLeg> legs;
  final Duration totalDuration;
  final double totalWalkMeters;
  final int transfers;
  final bool hasAnyDeviation;
  final bool hasSkippedStop;
  final double scoreMinutes;
  final DateTime? departureTime;
  final DateTime? arrivalTime;
  final int? primaryFrequencyMinutes;

  List<TripLeg> get transitLegs =>
      legs.where((l) => l.type == TripLegType.transit).toList(growable: false);

  bool get isPureWalk => transitLegs.isEmpty;
}

class _NearbyStop {
  const _NearbyStop(this.fermata, this.straightMeters);

  final FermataCercabile fermata;
  final double straightMeters;
}

class _RouteDirKey {
  const _RouteDirKey(this.routeId, this.directionId);

  final String routeId;
  final int directionId;

  @override
  bool operator ==(Object other) =>
      other is _RouteDirKey &&
      other.routeId == routeId &&
      other.directionId == directionId;

  @override
  int get hashCode => Object.hash(routeId, directionId);
}

/// Motore locale di pianificazione percorso (0 e 1 cambio) consapevole delle
/// deviazioni GTT e dei passaggi in tempo reale.
class TripPlanner {
  const TripPlanner();

  /// Velocità commerciale media stimata per autobus/tram GTT (~18 km/h).
  static const _busSpeedMetersPerSec = 5.0;

  /// Attesa media stimata in assenza di dati realtime dalla palina.
  static const _defaultWaitMinutes = 6;

  Future<List<TripOption>> plan({
    required GeoPoint origin,
    required GeoPoint destination,
    required IndiceFermate indice,
    required List<TransitLine> allLines,
    required Map<String, LineStatus> statuses,
    TripUpdatesGttSource? tripUpdates,
    WalkingRouter? walkingRouter,
    DateTime? now,
    double maxWalkMeters = 800,
    TimetableBundle? timetable,
    NetworkDeviationsSummary? networkDeviations,
    RealtimeDelayOverlay? realtimeOverlay,
    QueryTimeMode timeMode = QueryTimeMode.departNow,
    int maxTransfers = 2,
    bool preferLessWalking = false,
    bool avoidDeviations = false,
    Future<RouteShape?> Function(String routeId, int directionId)? loadShape,
  }) async {
    final refNow = now ?? DateTime.now();

    if (timetable != null) {
      final raptorOptions = const RaptorRouter().route(
        RaptorQuery(
          origin: origin,
          destination: destination,
          time: refNow,
          timeMode: timeMode,
          maxTransfers: maxTransfers,
          maxWalkMeters: math.max(maxWalkMeters, 900),
          preferLessWalking: preferLessWalking,
          avoidDeviations: avoidDeviations,
        ),
        timetable: timetable,
        realtime: realtimeOverlay,
        deviations: networkDeviations ?? _summaryFromStatuses(statuses, refNow),
      );
      if (raptorOptions.isNotEmpty) {
        final hydrated = await _hydrateRaptorOptions(
          raptorOptions,
          statuses: statuses,
          walkingRouter: walkingRouter,
          loadShape: loadShape,
        );
        return _verifyTransfers(hydrated, tripUpdates: tripUpdates, now: refNow);
      }
    }
    final lineById = {for (final l in allLines) l.routeId: l};
    for (final s in statuses.values) {
      lineById.putIfAbsent(s.line.routeId, () => s.line);
    }

    final originPt = origin.meters;
    final destPt = destination.meters;
    final directMeters = originPt.distanceTo(destPt);

    final originStops = _nearestStops(indice.fermate, originPt, maxWalkMeters, 15);
    final destStops = _nearestStops(indice.fermate, destPt, maxWalkMeters, 15);

    // Mappa (routeId, directionId) -> fermate servite sull'intera rete.
    final stopsByRouteDir = <_RouteDirKey, List<FermataCercabile>>{};
    for (final f in indice.fermate) {
      for (final p in f.passaggi) {
        (stopsByRouteDir[_RouteDirKey(p.routeId, p.directionId)] ??= []).add(f);
      }
    }

    final candidates = <TripOption>[];

    // 1. Opzione solo a piedi per brevi distanze.
    if (directMeters <= 1800) {
      final walkOnly = WalkingRouter.fallback(origin, destination, directMeters);
      candidates.add(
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
              (preferLessWalking ? walkOnly.distanceMeters / 40.0 : 0.0),
        ),
      );
    }

    // 2. Opzioni dirette (0 cambi).
    final destByRouteDir = <_RouteDirKey, List<_NearbyStop>>{};
    for (final d in destStops) {
      for (final p in d.fermata.passaggi) {
        (destByRouteDir[_RouteDirKey(p.routeId, p.directionId)] ??= []).add(d);
      }
    }

    final originRouteDirs = <_RouteDirKey, List<_NearbyStop>>{};
    for (final o in originStops) {
      for (final p in o.fermata.passaggi) {
        (originRouteDirs[_RouteDirKey(p.routeId, p.directionId)] ??= []).add(o);
      }
    }

    for (final entry in originRouteDirs.entries) {
      final key = entry.key;
      final destMatches = destByRouteDir[key];
      if (destMatches == null || destMatches.isEmpty) continue;

      final line = lineById[key.routeId] ??
          TransitLine(routeId: key.routeId, shortName: key.routeId);
      final status = statuses[key.routeId];
      final shape = _shapeFor(status, key.directionId);

      for (final o in entry.value) {
        for (final d in destMatches) {
          if (o.fermata.stop.id == d.fermata.stop.id) continue;
          if (!_validRideOrder(
            board: o.fermata.stop,
            alight: d.fermata.stop,
            originPt: originPt,
            destPt: destPt,
            shape: shape,
          )) {
            continue;
          }

          final opt = _buildOption(
            origin: origin,
            destination: destination,
            preferLessWalking: preferLessWalking,
            avoidDeviations: avoidDeviations,
            legsSpec: [
              (
                line: line,
                directionId: key.directionId,
                board: o.fermata.stop,
                alight: d.fermata.stop,
                status: status,
                shape: shape,
                headsign: shape?.headsign ??
                    indice.capolineaDi(key.routeId, key.directionId),
              ),
            ],
          );
          if (opt != null) candidates.add(opt);
        }
      }
    }

    // 3. Opzioni con 1 cambio.
    for (final entryA in originRouteDirs.entries) {
      final keyA = entryA.key;
      final stopsA = stopsByRouteDir[keyA];
      if (stopsA == null || stopsA.isEmpty) continue;

      final lineA = lineById[keyA.routeId] ??
          TransitLine(routeId: keyA.routeId, shortName: keyA.routeId);
      final statusA = statuses[keyA.routeId];
      final shapeA = _shapeFor(statusA, keyA.directionId);

      for (final entryB in destByRouteDir.entries) {
        final keyB = entryB.key;
        if (keyA.routeId == keyB.routeId) continue;
        final stopsB = stopsByRouteDir[keyB];
        if (stopsB == null || stopsB.isEmpty) continue;

        final lineB = lineById[keyB.routeId] ??
            TransitLine(routeId: keyB.routeId, shortName: keyB.routeId);
        final statusB = statuses[keyB.routeId];
        final shapeB = _shapeFor(statusB, keyB.directionId);

        // Trova il miglior punto di interscambio (<= 200 m tra discesa A e salita B).
        final transferPair = _bestTransferPair(
          originStops: entryA.value,
          destStops: entryB.value,
          stopsA: stopsA,
          stopsB: stopsB,
          shapeA: shapeA,
          shapeB: shapeB,
          originPt: originPt,
          destPt: destPt,
        );
        if (transferPair == null) continue;

        final opt = _buildOption(
          origin: origin,
          destination: destination,
          preferLessWalking: preferLessWalking,
          avoidDeviations: avoidDeviations,
          legsSpec: [
            (
              line: lineA,
              directionId: keyA.directionId,
              board: transferPair.boardA,
              alight: transferPair.alightA,
              status: statusA,
              shape: shapeA,
              headsign: shapeA?.headsign ??
                  indice.capolineaDi(keyA.routeId, keyA.directionId),
            ),
            (
              line: lineB,
              directionId: keyB.directionId,
              board: transferPair.boardB,
              alight: transferPair.alightB,
              status: statusB,
              shape: shapeB,
              headsign: shapeB?.headsign ??
                  indice.capolineaDi(keyB.routeId, keyB.directionId),
            ),
          ],
        );
        if (opt != null) candidates.add(opt);
      }
    }

    // Deduplica per sequenza di linee prima di arricchire con rete/realtime.
    final deduped = _deduplicate(candidates);
    deduped.sort((a, b) => a.scoreMinutes.compareTo(b.scoreMinutes));
    final top = deduped.take(6).toList();

    // Arricchisce le top opzioni con tempi reali, polilinee reali (shapes.txt) e camminata Valhalla.
    if (tripUpdates != null || walkingRouter != null || loadShape != null) {
      final arriviCache = <String, ArriviFermata?>{};
      final shapeCache = <(String, int), RouteShape?>{};
      for (var i = 0; i < top.length && i < 5; i++) {
        top[i] = await _enrichOption(
          top[i],
          statuses: statuses,
          tripUpdates: tripUpdates,
          walkingRouter: walkingRouter,
          loadShape: loadShape,
          shapeCache: shapeCache,
          arriviCache: arriviCache,
          now: refNow,
          preferLessWalking: preferLessWalking,
          avoidDeviations: avoidDeviations,
        );
      }
      top.sort((a, b) => a.scoreMinutes.compareTo(b.scoreMinutes));
    }

    final verified = await _verifyTransfers(
      top.take(5).toList(growable: false),
      tripUpdates: tripUpdates,
      now: refNow,
    );
    return verified;
  }

  Future<List<TripOption>> _verifyTransfers(
    List<TripOption> options, {
    TripUpdatesGttSource? tripUpdates,
    required DateTime now,
  }) async {
    if (tripUpdates == null || options.isEmpty) return options;
    final cache = <String, ArriviFermata?>{};
    const verifier = TransferConnectionVerifier();
    final out = <TripOption>[];
    var verified = 0;

    for (final opt in options) {
      if (opt.transfers >= 1 && verified < 3) {
        verified++;
        out.add(
          await verifier.verifyOption(
            opt,
            tripUpdates: tripUpdates,
            cache: cache,
            now: now,
          ),
        );
      } else {
        out.add(opt);
      }
    }
    return out;
  }

  List<_NearbyStop> _nearestStops(
    List<FermataCercabile> fermate,
    Point targetPt,
    double maxMeters,
    int limit,
  ) {
    final metroMax = math.max(maxMeters, 1200.0);
    final matches = <_NearbyStop>[];
    for (final f in fermate) {
      if (f.passaggi.isEmpty) continue;
      final isMetro = f.passaggi.any((p) {
        final up = p.routeId.toUpperCase();
        return up == 'M1' || up.startsWith('M1');
      });
      final d = f.stop.position.meters.distanceTo(targetPt);
      if (d <= (isMetro ? metroMax : maxMeters)) {
        matches.add(_NearbyStop(f, d));
      }
    }
    matches.sort((a, b) => a.straightMeters.compareTo(b.straightMeters));
    return matches.length <= limit ? matches : matches.sublist(0, limit);
  }

  RouteShape? _shapeFor(LineStatus? status, int directionId) {
    if (status == null) return null;
    for (final s in status.mainShapes) {
      if (s.directionId == directionId) return s;
    }
    for (final s in status.allShapes) {
      if (s.directionId == directionId) return s;
    }
    return null;
  }

  bool _validRideOrder({
    required TransitStop board,
    required TransitStop alight,
    required Point originPt,
    required Point destPt,
    RouteShape? shape,
  }) {
    final rideMeters = board.position.meters.distanceTo(alight.position.meters);
    if (rideMeters < 100) return false;

    if (shape != null && shape.points.length >= 2) {
      final boardIdx = shape.stops.indexWhere((s) => s.id == board.id);
      final alightIdx = shape.stops.indexWhere((s) => s.id == alight.id);
      if (boardIdx >= 0 && alightIdx >= 0) {
        return boardIdx < alightIdx;
      }
      final boardProj =
          Geometry.projectOnPolyline(board.position.meters, shape.meters);
      final alightProj =
          Geometry.projectOnPolyline(alight.position.meters, shape.meters);
      return boardProj.alongMeters + 50 < alightProj.alongMeters;
    }

    // Senza shape caricata, verifica che la tratta riduca la distanza verso destinazione.
    final boardToDest = board.position.meters.distanceTo(destPt);
    final alightToDest = alight.position.meters.distanceTo(destPt);
    if (alightToDest >= boardToDest - 60) return false;

    final walkOnly = originPt.distanceTo(destPt);
    final walkWithBus = originPt.distanceTo(board.position.meters) + alightToDest;
    return walkWithBus < walkOnly + 250;
  }

  ({
    TransitStop boardA,
    TransitStop alightA,
    TransitStop boardB,
    TransitStop alightB,
  })? _bestTransferPair({
    required List<_NearbyStop> originStops,
    required List<_NearbyStop> destStops,
    required List<FermataCercabile> stopsA,
    required List<FermataCercabile> stopsB,
    required RouteShape? shapeA,
    required RouteShape? shapeB,
    required Point originPt,
    required Point destPt,
  }) {
    final oBest = originStops.first;
    final dBest = destStops.first;

    double bestScore = double.infinity;
    ({
      TransitStop boardA,
      TransitStop alightA,
      TransitStop boardB,
      TransitStop alightB,
    })? best;

    for (final fA in stopsA) {
      if (fA.stop.id == oBest.fermata.stop.id) continue;
      final ptA = fA.stop.position.meters;

      for (final fB in stopsB) {
        if (fB.stop.id == dBest.fermata.stop.id) continue;
        final transferWalk = fA.stop.id == fB.stop.id
            ? 0.0
            : ptA.distanceTo(fB.stop.position.meters);
        if (transferWalk > 200) continue;

        if (!_validRideOrder(
          board: oBest.fermata.stop,
          alight: fA.stop,
          originPt: originPt,
          destPt: ptA,
          shape: shapeA,
        )) {
          continue;
        }
        if (!_validRideOrder(
          board: fB.stop,
          alight: dBest.fermata.stop,
          originPt: ptA,
          destPt: destPt,
          shape: shapeB,
        )) {
          continue;
        }

        final rideAMeters =
            oBest.fermata.stop.position.meters.distanceTo(ptA);
        final rideBMeters =
            fB.stop.position.meters.distanceTo(dBest.fermata.stop.position.meters);
        final score = oBest.straightMeters +
            dBest.straightMeters +
            transferWalk * 3.0 +
            (rideAMeters + rideBMeters) * 0.25;

        if (score < bestScore) {
          bestScore = score;
          best = (
            boardA: oBest.fermata.stop,
            alightA: fA.stop,
            boardB: fB.stop,
            alightB: dBest.fermata.stop,
          );
        }
      }
    }
    return best;
  }

  TripOption? _buildOption({
    required GeoPoint origin,
    required GeoPoint destination,
    bool preferLessWalking = false,
    bool avoidDeviations = false,
    required List<
        ({
          TransitLine line,
          int directionId,
          TransitStop board,
          TransitStop alight,
          LineStatus? status,
          RouteShape? shape,
          String? headsign,
        })> legsSpec,
  }) {
    final legs = <TripLeg>[];
    var totalSeconds = 0;
    var totalWalkMeters = 0.0;
    var penaltyMinutes = 0.0;
    var hasAnyDeviation = false;
    var hasSkippedStop = false;

    GeoPoint cursor = origin;
    for (var i = 0; i < legsSpec.length; i++) {
      final spec = legsSpec[i];

      // Camminata fino alla fermata di salita (o cambio).
      final walkLeg = WalkingRouter.fallback(cursor, spec.board.position);
      if (walkLeg.distanceMeters >= 20) {
        legs.add(
          TripLeg(
            type: TripLegType.walk,
            duration: walkLeg.duration,
            distanceMeters: walkLeg.distanceMeters,
            geometry: walkLeg.points,
            toStop: spec.board,
          ),
        );
        totalSeconds += walkLeg.duration.inSeconds;
        totalWalkMeters += walkLeg.distanceMeters;
      }

      final devInfo = _deviationCheck(
        status: spec.status,
        directionId: spec.directionId,
        board: spec.board,
        alight: spec.alight,
      );
      if (devInfo.hasDeviation) {
        hasAnyDeviation = true;
        penaltyMinutes += avoidDeviations ? 14.0 : 4.0;
      }
      if (devInfo.hasSkippedStop) {
        hasSkippedStop = true;
        penaltyMinutes += 20.0;
      }

      const wait = Duration(minutes: _defaultWaitMinutes);
      final rideGeometry = _transitGeometry(spec.shape, spec.board, spec.alight);
      final rideMeters = math.max(
        100.0,
        Geometry.length(rideGeometry.map((p) => p.meters).toList()),
      );
      final rideSeconds = (rideMeters / _busSpeedMetersPerSec).round().clamp(60, 5400);
      final legDuration = wait + Duration(seconds: rideSeconds);

      legs.add(
        TripLeg(
          type: TripLegType.transit,
          duration: legDuration,
          distanceMeters: rideMeters,
          geometry: rideGeometry,
          fromStop: spec.board,
          toStop: spec.alight,
          line: spec.line,
          directionId: spec.directionId,
          headsign: spec.headsign != null
              ? DisplayNames.direction(spec.headsign!, longName: spec.line.longName)
              : null,
          waitDuration: wait,
          hasDeviation: devInfo.hasDeviation,
          isSkippedStopWarning: devInfo.hasSkippedStop,
        ),
      );
      totalSeconds += legDuration.inSeconds;
      cursor = spec.alight.position;

      if (i > 0) {
        penaltyMinutes += 5.0; // penalità cambio
      }
    }

    // Camminata finale dall'ultima fermata a destination.
    final finalWalk = WalkingRouter.fallback(cursor, destination);
    if (finalWalk.distanceMeters >= 20) {
      legs.add(
        TripLeg(
          type: TripLegType.walk,
          duration: finalWalk.duration,
          distanceMeters: finalWalk.distanceMeters,
          geometry: finalWalk.points,
          fromStop: legsSpec.last.alight,
        ),
      );
      totalSeconds += finalWalk.duration.inSeconds;
      totalWalkMeters += finalWalk.distanceMeters;
    }

    if (preferLessWalking) {
      penaltyMinutes += totalWalkMeters / 40.0;
    }

    final sig = legsSpec
        .map((s) => '${s.line.routeId}:${s.directionId}:${s.board.id}->${s.alight.id}')
        .join('|');
    final totalDuration = Duration(seconds: totalSeconds);

    return TripOption(
      id: sig,
      legs: legs,
      totalDuration: totalDuration,
      totalWalkMeters: totalWalkMeters,
      transfers: math.max(0, legsSpec.length - 1),
      hasAnyDeviation: hasAnyDeviation,
      hasSkippedStop: hasSkippedStop,
      scoreMinutes: totalDuration.inSeconds / 60.0 + penaltyMinutes,
    );
  }

  ({bool hasDeviation, bool hasSkippedStop}) _deviationCheck({
    required LineStatus? status,
    required int directionId,
    required TransitStop board,
    required TransitStop alight,
  }) {
    if (status == null) return (hasDeviation: false, hasSkippedStop: false);
    final active = status.activeReports;
    if (active.isEmpty) return (hasDeviation: false, hasSkippedStop: false);

    var hasDeviation = false;
    var hasSkipped = false;

    for (final r in active) {
      if (r.shape.directionId == directionId) {
        hasDeviation = true;
      }
      final skipped = r.skippedStops;
      for (final imp in skipped) {
        if (!imp.isSkipped) continue;
        final matchesBoard = imp.stop.id == board.id ||
            (board.code != null && imp.stop.code == board.code);
        final matchesAlight = imp.stop.id == alight.id ||
            (alight.code != null && imp.stop.code == alight.code);
        if (matchesBoard || matchesAlight) {
          hasSkipped = true;
        }
      }
    }
    // Se esistono report attivi sulla linea ma nessun shape combacia con directionId,
    // segnaliamo comunque la presenza di deviazioni sulla linea se impattano.
    if (!hasDeviation && active.isNotEmpty) {
      hasDeviation = true;
    }
    return (hasDeviation: hasDeviation, hasSkippedStop: hasSkipped);
  }

  List<GeoPoint> _transitGeometry(
    RouteShape? shape,
    TransitStop board,
    TransitStop alight,
  ) {
    if (shape == null || shape.points.length < 2) {
      return [board.position, alight.position];
    }
    final lineMeters = shape.meters;
    final pBoard = Geometry.projectOnPolyline(board.position.meters, lineMeters);
    final pAlight = Geometry.projectOnPolyline(
      alight.position.meters,
      lineMeters,
      fromAlong: pBoard.alongMeters,
    );
    if (pAlight.alongMeters <= pBoard.alongMeters) {
      return [board.position, alight.position];
    }

    final startIdx = (pBoard.segmentIndex + 1).clamp(0, shape.points.length);
    final endIdx = pAlight.segmentIndex.clamp(0, shape.points.length - 1);
    final out = <GeoPoint>[board.position];
    if (startIdx <= endIdx) {
      out.addAll(shape.points.sublist(startIdx, endIdx + 1));
    }
    out.add(alight.position);
    return out;
  }

  List<TripOption> _deduplicate(List<TripOption> candidates) {
    final bestByKey = <String, TripOption>{};
    for (final opt in candidates) {
      final key = opt.isPureWalk
          ? 'walk-only'
          : opt.transitLegs
              .map((l) =>
                  (l.line?.shortName ?? l.line?.routeId ?? '').toUpperCase())
              .join('->');
      final existing = bestByKey[key];
      if (existing == null ||
          opt.scoreMinutes < existing.scoreMinutes - 0.5 ||
          ((opt.scoreMinutes - existing.scoreMinutes).abs() <= 0.5 &&
              opt.totalWalkMeters < existing.totalWalkMeters)) {
        bestByKey[key] = opt;
      }
    }
    return bestByKey.values.toList();
  }

  Future<TripOption> _enrichOption(
    TripOption option, {
    required Map<String, LineStatus> statuses,
    TripUpdatesGttSource? tripUpdates,
    WalkingRouter? walkingRouter,
    Future<RouteShape?> Function(String routeId, int directionId)? loadShape,
    required Map<(String, int), RouteShape?> shapeCache,
    required Map<String, ArriviFermata?> arriviCache,
    required DateTime now,
    bool preferLessWalking = false,
    bool avoidDeviations = false,
  }) async {
    final updatedLegs = <TripLeg>[];
    var totalSeconds = 0;
    var totalWalkMeters = 0.0;
    var penaltyMinutes = option.transfers * 5.0;
    var transitIdx = 0;
    var walkBeforeTransitSeconds = 0;

    for (final leg in option.legs) {
      if (leg.type == TripLegType.walk) {
        var walkLeg = leg;
        if (walkingRouter != null && leg.geometry.length >= 2) {
          final routed = await walkingRouter.route(
            leg.geometry.first,
            leg.geometry.last,
          );
          walkLeg = leg.copyWith(
            duration: routed.duration,
            distanceMeters: routed.distanceMeters,
            geometry: routed.points,
          );
        }
        updatedLegs.add(walkLeg);
        totalSeconds += walkLeg.duration.inSeconds;
        totalWalkMeters += walkLeg.distanceMeters;
        if (transitIdx == 0) {
          walkBeforeTransitSeconds += walkLeg.duration.inSeconds;
        }
      } else {
        final isFirstTransit = transitIdx == 0;
        transitIdx++;
        var transitLeg = leg;
        if (leg.hasDeviation) {
          penaltyMinutes += avoidDeviations ? 14.0 : 4.0;
        }
        if (leg.isSkippedStopWarning) penaltyMinutes += 20.0;

        final stop = leg.fromStop;
        final toStop = leg.toStop;
        final line = leg.line;

        // Carica la geometria reale della linea da shapes.txt se mancante/dritto.
        if (transitLeg.geometry.length <= 2 &&
            line != null &&
            stop != null &&
            toStop != null) {
          final poly = await _resolveTransitGeometry(
            line: line,
            preferredDir: leg.directionId ?? 0,
            from: stop,
            to: toStop,
            statuses: statuses,
            loadShape: loadShape,
            shapeCache: shapeCache,
          );
          if (poly.length > 2) {
            final polyMeters = math.max(
              100.0,
              Geometry.length(poly.map((p) => p.meters).toList()),
            );
            final oldWait =
                transitLeg.waitDuration ?? const Duration(minutes: _defaultWaitMinutes);
            final rideSec =
                (polyMeters / _busSpeedMetersPerSec).round().clamp(180, 5400);
            transitLeg = transitLeg.copyWith(
              geometry: poly,
              distanceMeters: polyMeters,
              duration: oldWait + Duration(seconds: rideSec),
            );
          }
        }

        if (isFirstTransit &&
            !transitLeg.isMetroStatic &&
            tripUpdates != null &&
            stop != null &&
            line != null &&
            stop.code != null &&
            stop.code!.isNotEmpty) {
          final palina = stop.code!;
          ArriviFermata? arrivi;
          if (arriviCache.containsKey(palina)) {
            arrivi = arriviCache[palina];
          } else {
            try {
              arrivi = await tripUpdates.fetchArriviPalina(
                palina,
                stopId: stop.id,
              );
            } on Object {
              arrivi = null;
            }
            arriviCache[palina] = arrivi;
          }

          if (arrivi != null) {
            final match = arrivi.linee
                .where(
                  (a) =>
                      a.linea.toUpperCase() == line.shortName.toUpperCase() ||
                      a.linea.toUpperCase() == line.routeId.toUpperCase(),
                )
                .firstOrNull;
            final minWalkMin = (walkBeforeTransitSeconds / 60.0).floor();
            final validPassaggi =
                (match?.passaggi ?? const <PassaggioArrivo>[])
                    .where((p) {
                      final m = p.minutiMancanti(now);
                      return m != null && m >= minWalkMin && m <= 60;
                    })
                    .toList();
            final next = validPassaggi.isNotEmpty
                ? validPassaggi.first
                : match?.prossimoPassaggio;
            final mins = next?.minutiMancanti(now);
            if (next != null && mins != null && mins >= 0 && mins <= 60) {
              final depTime = now.add(Duration(minutes: mins));
              final oldWait =
                  transitLeg.waitDuration ?? const Duration(minutes: _defaultWaitMinutes);
              final rawRide = transitLeg.duration - oldWait;
              final rideOnly = rawRide.inSeconds >= 180
                  ? rawRide
                  : Duration(
                      seconds: math.max(
                        180,
                        (transitLeg.distanceMeters / _busSpeedMetersPerSec).round(),
                      ),
                    );
              final newWait = Duration(minutes: mins);
              transitLeg = transitLeg.copyWith(
                waitDuration: newWait,
                duration: newWait + rideOnly,
                isRealtime: next.isRealtime,
                departureTimeLabel: next.etichettaTempo(now),
                scheduledDeparture: depTime,
                scheduledArrival: depTime.add(rideOnly),
              );
            } else {
              // Nessun passaggio imminente su questa linea alla fermata: penalizza forte.
              penaltyMinutes += 35.0;
            }
          }
        }
        updatedLegs.add(transitLeg);
        totalSeconds += transitLeg.duration.inSeconds;
      }
    }

    if (preferLessWalking) {
      penaltyMinutes += totalWalkMeters / 40.0;
    }

    final totalDuration = Duration(seconds: totalSeconds);
    return TripOption(
      id: option.id,
      legs: updatedLegs,
      totalDuration: totalDuration,
      totalWalkMeters: totalWalkMeters,
      transfers: option.transfers,
      hasAnyDeviation: option.hasAnyDeviation,
      hasSkippedStop: option.hasSkippedStop,
      scoreMinutes: totalDuration.inSeconds / 60.0 + penaltyMinutes,
      departureTime: option.departureTime ?? now,
      arrivalTime: now.add(totalDuration),
      primaryFrequencyMinutes: option.primaryFrequencyMinutes,
    );
  }

  NetworkDeviationsSummary _summaryFromStatuses(
    Map<String, LineStatus> statuses,
    DateTime refNow,
  ) {
    final byRoute = <String, RouteDeviationSummary>{};
    for (final e in statuses.entries) {
      final active = e.value.activeReports;
      if (active.isEmpty) continue;
      final susp = <String>{};
      final skip = <String>{};
      for (final r in active) {
        for (final imp in r.skippedStops) {
          if (imp.status == StopStatus.declaredSuspended) {
            susp.add(imp.stop.id);
          } else if (imp.status == StopStatus.skipped) {
            skip.add(imp.stop.id);
          }
        }
      }
      byRoute[e.key] = RouteDeviationSummary(
        routeId: e.key,
        hasActiveDeviation: true,
        suspendedStopIds: susp,
        skippedStopIds: skip,
      );
    }
    return NetworkDeviationsSummary(
      feedVersion: null,
      generatedAt: refNow,
      byRoute: byRoute,
    );
  }

  Future<List<TripOption>> _hydrateRaptorOptions(
    List<TripOption> options, {
    required Map<String, LineStatus> statuses,
    WalkingRouter? walkingRouter,
    Future<RouteShape?> Function(String routeId, int directionId)? loadShape,
  }) async {
    final shapeCache = <(String, int), RouteShape?>{};
    final out = <TripOption>[];

    for (var i = 0; i < options.length; i++) {
      final opt = options[i];
      if (i >= 5) {
        out.add(opt);
        continue;
      }
      final updatedLegs = <TripLeg>[];
      var walkMeters = 0.0;
      for (final leg in opt.legs) {
        if (leg.type == TripLegType.walk) {
          var w = leg;
          if (walkingRouter != null && leg.geometry.length >= 2) {
            final routed = await walkingRouter.route(
              leg.geometry.first,
              leg.geometry.last,
            );
            w = leg.copyWith(
              distanceMeters: routed.distanceMeters,
              geometry: routed.points,
            );
          }
          updatedLegs.add(w);
          walkMeters += w.distanceMeters;
        } else {
          var t = leg;
          final line = leg.line;
          final dir = leg.directionId ?? 0;
          final from = leg.fromStop;
          final to = leg.toStop;
          if (line != null && from != null && to != null) {
            final poly = await _resolveTransitGeometry(
              line: line,
              preferredDir: dir,
              from: from,
              to: to,
              statuses: statuses,
              loadShape: loadShape,
              shapeCache: shapeCache,
            );
            if (poly.length > 2) {
              t = leg.copyWith(
                geometry: poly,
                distanceMeters: Geometry.length(
                  poly.map((p) => p.meters).toList(),
                ),
              );
            }
          }
          updatedLegs.add(t);
        }
      }

      out.add(
        TripOption(
          id: opt.id,
          legs: updatedLegs,
          totalDuration: opt.totalDuration,
          totalWalkMeters: walkMeters,
          transfers: opt.transfers,
          hasAnyDeviation: opt.hasAnyDeviation,
          hasSkippedStop: opt.hasSkippedStop,
          scoreMinutes: opt.scoreMinutes,
          departureTime: opt.departureTime,
          arrivalTime: opt.arrivalTime,
          primaryFrequencyMinutes: opt.primaryFrequencyMinutes,
        ),
      );
    }
    return out;
  }

  /// Risolve la polilinea reale del mezzo lungo `shapes.txt`, provando anche
  /// la direzione opposta se `preferredDir` non copre `from -> to` in ordine.
  Future<List<GeoPoint>> _resolveTransitGeometry({
    required TransitLine line,
    required int preferredDir,
    required TransitStop from,
    required TransitStop to,
    required Map<String, LineStatus> statuses,
    required Future<RouteShape?> Function(String routeId, int directionId)?
        loadShape,
    required Map<(String, int), RouteShape?> shapeCache,
  }) async {
    Future<RouteShape?> getShape(int dir) async {
      final key = (line.routeId, dir);
      if (shapeCache.containsKey(key)) return shapeCache[key];
      var s = _shapeFor(statuses[line.routeId], dir);
      if (s == null && loadShape != null) {
        try {
          s = await loadShape(line.routeId, dir);
        } on Object {
          s = null;
        }
      }
      shapeCache[key] = s;
      return s;
    }

    final primary = await getShape(preferredDir);
    if (primary != null) {
      final poly = _transitGeometry(primary, from, to);
      if (poly.length > 2) return poly;
    }

    final altDir = preferredDir == 0 ? 1 : 0;
    final alt = await getShape(altDir);
    if (alt != null) {
      final poly = _transitGeometry(alt, from, to);
      if (poly.length > 2) return poly;
    }

    return [from.position, to.position];
  }
}
