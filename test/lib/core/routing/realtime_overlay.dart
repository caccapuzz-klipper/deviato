import 'package:gtfs_realtime_bindings/gtfs_realtime_bindings.dart';

import '../config.dart';
import '../net/gtt_http.dart';
import 'timetable_data.dart';

/// Sovrapposizione dei ritardi/anticipi e corse soppresse dal feed GTFS-Realtime
/// `trip_update.aspx` di GTT.
///
/// Per la Metro (`route_type == 1`), i tempi restano **sempre statici** da GTFS:
/// l'API GTT espone per la metro soltanto passaggi "previsti", non telemetria GPS.
class RealtimeDelayOverlay {
  const RealtimeDelayOverlay({
    required this.tripDelaysSec,
    required this.stopDelaysByTrip,
    required this.cancelledTripIds,
    required this.fetchedAt,
  });

  factory RealtimeDelayOverlay.empty() => RealtimeDelayOverlay(
        tripDelaysSec: const {},
        stopDelaysByTrip: const {},
        cancelledTripIds: const {},
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );

  final Map<String, int> tripDelaysSec;
  final Map<String, Map<String, int>> stopDelaysByTrip;
  final Set<String> cancelledTripIds;
  final DateTime fetchedAt;

  bool get isEmpty =>
      tripDelaysSec.isEmpty &&
      stopDelaysByTrip.isEmpty &&
      cancelledTripIds.isEmpty;

  /// Decodifica il feed binario GTFS-Realtime `trip_update.aspx`.
  static RealtimeDelayOverlay fromBytes(List<int> bytes, {DateTime? now}) {
    final feed = FeedMessage.fromBuffer(bytes);
    return fromFeedMessage(feed, now: now);
  }

  static RealtimeDelayOverlay fromFeedMessage(
    FeedMessage feed, {
    DateTime? now,
  }) {
    final tripDelays = <String, int>{};
    final stopDelays = <String, Map<String, int>>{};
    final cancelled = <String>{};

    for (final entity in feed.entity) {
      if (!entity.hasTripUpdate()) continue;
      final tu = entity.tripUpdate;
      final tripId = tu.trip.tripId;
      if (tripId.isEmpty) continue;

      if (tu.trip.scheduleRelationship ==
          TripDescriptor_ScheduleRelationship.CANCELED) {
        cancelled.add(tripId);
        continue;
      }

      if (tu.hasDelay()) {
        tripDelays[tripId] = tu.delay;
      }

      final perStop = <String, int>{};
      int? lastKnownDelay = tu.hasDelay() ? tu.delay : null;
      for (final stu in tu.stopTimeUpdate) {
        if (stu.scheduleRelationship ==
            TripUpdate_StopTimeUpdate_ScheduleRelationship.SKIPPED) {
          continue;
        }
        int? d;
        if (stu.hasDeparture() && stu.departure.hasDelay()) {
          d = stu.departure.delay;
        } else if (stu.hasArrival() && stu.arrival.hasDelay()) {
          d = stu.arrival.delay;
        } else {
          d = lastKnownDelay;
        }
        if (d != null) {
          final delayVal = d;
          lastKnownDelay = delayVal;
          if (stu.stopId.isNotEmpty) {
            perStop[stu.stopId] = delayVal;
          }
          tripDelays.putIfAbsent(tripId, () => delayVal);
        }
      }
      if (perStop.isNotEmpty) {
        stopDelays[tripId] = perStop;
      }
    }

    return RealtimeDelayOverlay(
      tripDelaysSec: tripDelays,
      stopDelaysByTrip: stopDelays,
      cancelledTripIds: cancelled,
      fetchedAt: now ?? DateTime.now(),
    );
  }

  /// Ritardo in secondi per una specifica fermata della corsa, oppure `null`
  /// se il dato è solo programmato (incluso sempre per Metro M1).
  int? delaySecondsFor({
    required TimetablePattern pattern,
    required TimetableTrip trip,
    required String stopId,
  }) {
    // Regola esplicita: Metro M1 resta sempre sugli orari statici GTFS.
    if (pattern.isMetro) return null;
    final perStop = stopDelaysByTrip[trip.tripId];
    if (perStop != null && perStop.containsKey(stopId)) {
      return perStop[stopId];
    }
    return tripDelaysSec[trip.tripId];
  }

  bool isCancelled(TimetablePattern pattern, TimetableTrip trip) {
    if (pattern.isMetro) return false;
    return cancelledTripIds.contains(trip.tripId);
  }
}

/// Scarica e memorizza in cache (30 s) l'overlay GTFS-Realtime di rete.
class RealtimeOverlayService {
  RealtimeOverlayService({
    GttHttp? http,
    this.cacheTtl = const Duration(seconds: 30),
  }) : _http = http ?? GttHttp();

  final GttHttp _http;
  final Duration cacheTtl;

  RealtimeDelayOverlay? _cached;
  Future<RealtimeDelayOverlay>? _inFlight;

  Future<RealtimeDelayOverlay> fetch({bool force = false}) {
    final c = _cached;
    if (!force &&
        c != null &&
        DateTime.now().difference(c.fetchedAt) < cacheTtl) {
      return Future.value(c);
    }
    final inflight = _inFlight;
    if (inflight != null) return inflight;

    final f = _load().whenComplete(() => _inFlight = null);
    _inFlight = f;
    return f;
  }

  Future<RealtimeDelayOverlay> _load() async {
    try {
      final bytes = await _http.getBytes(GttConfig.tripUpdatesUrl);
      final overlay = RealtimeDelayOverlay.fromBytes(bytes);
      _cached = overlay;
      return overlay;
    } on Object {
      return _cached ?? RealtimeDelayOverlay.empty();
    }
  }
}
