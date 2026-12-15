import 'package:gtfs_realtime_bindings/gtfs_realtime_bindings.dart';

import '../config.dart';
import '../geo/projection.dart';
import '../net/gtt_http.dart';

/// Dove si trova un mezzo, adesso.
class VehicleObservation {
  const VehicleObservation({
    required this.vehicleId,
    required this.routeId,
    required this.position,
    required this.seenAt,
    this.tripId,
    this.bearing,
  });

  final String vehicleId;
  final String routeId;
  final GeoPoint position;
  final DateTime seenAt;

  /// Popolato nel 76,6% dei casi (misurato). Quando c'e', dice esattamente
  /// quale corsa sta facendo il mezzo.
  final String? tripId;
  final double? bearing;

  @override
  String toString() => '$vehicleId@$position';
}

/// Cosa c'era nel feed a un dato istante.
///
/// Distingue due cose che sembrano uguali e non lo sono: "nessun mezzo su
/// questa linea" e "GTT non sta pubblicando le posizioni di nessuno".
class VehicleSnapshot {
  const VehicleSnapshot({required this.matching, required this.totalInFeed});

  /// I mezzi della linea richiesta.
  final List<VehicleObservation> matching;

  /// Quanti mezzi c'erano in tutto il feed, tutte le linee.
  final int totalInFeed;

  /// Il feed e' spento: GTT non sta pubblicando NIENTE.
  ///
  /// MISURATO il 31/07/2026: dopo le 23:30 `vehicle_position` restituisce
  /// un protobuf vuoto di 15 byte, mentre `trip_update` e `alerts`
  /// continuano a rispondere. I mezzi pero' circolano davvero — il GTFS
  /// ha corse programmate fino alle 01:52. Quindi feed vuoto NON
  /// significa servizio finito, e dirlo sarebbe una bugia.
  bool get feedIsOff => totalInFeed == 0;
}

/// Legge le posizioni dei mezzi dal feed GTFS-Realtime di GTT.
///
/// Un dato utile ma sporco: MISURATO il 31/07/2026, circa il 3% dei mezzi
/// pubblica `lat=0, lon=0` — Null Island. Senza scartarle sono 5.000 km di
/// "fuori percorso" e un falso positivo garantito, che secondo §11.4 e' il
/// fallimento peggiore possibile.
class VehiclesSource {
  VehiclesSource({GttHttp? http}) : _http = http ?? GttHttp();

  final GttHttp _http;

  /// Normalizza un identificativo di linea GTT (`"3U"` → `"3"`, `"72U"` → `"72"`,
  /// lasciando intatti codici come `"M1"`, `"10N"`, `"72B"`).
  static String normalizeRouteKey(String raw) {
    final trimmed = raw.trim().toUpperCase();
    if (trimmed.length >= 2 &&
        RegExp(r'^\d+[USE]$').hasMatch(trimmed)) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  static bool routeMatches(String candidate, String target) =>
      candidate.trim().toUpperCase() == target.trim().toUpperCase() ||
      normalizeRouteKey(candidate) == normalizeRouteKey(target);

  Future<VehicleSnapshot> fetch({String? routeId}) async {
    final bytes = await _http.getBytes(GttConfig.vehiclesUrl);
    return parseSnapshot(bytes, routeId: routeId);
  }

  /// Decodifica il feed GTFS-RT una sola volta calcolando sia il totale
  /// complessivo sia i mezzi filtrati per [routeId].
  VehicleSnapshot parseSnapshot(List<int> bytes, {String? routeId}) {
    final feed = FeedMessage.fromBuffer(bytes);
    final now = DateTime.now();
    final matching = <VehicleObservation>[];
    var totalInFeed = 0;

    for (final entity in feed.entity) {
      if (!entity.hasVehicle()) continue;
      final v = entity.vehicle;
      if (!v.hasPosition()) continue;

      final p = GeoPoint(v.position.latitude, v.position.longitude);
      if (!p.isPlausible) continue; // Null Island e affini

      totalInFeed++;
      final route = v.trip.routeId;
      if (routeId != null && !routeMatches(route, routeId)) continue;

      matching.add(VehicleObservation(
        vehicleId: v.vehicle.id.isNotEmpty ? v.vehicle.id : entity.id,
        routeId: route,
        position: p,
        tripId: v.trip.tripId.isEmpty ? null : v.trip.tripId,
        bearing: v.position.hasBearing() ? v.position.bearing : null,
        seenAt: v.hasTimestamp() && v.timestamp > 0
            ? DateTime.fromMillisecondsSinceEpoch(v.timestamp.toInt() * 1000)
            : now,
      ));
    }
    return VehicleSnapshot(matching: matching, totalInFeed: totalInFeed);
  }

  /// Separato da [fetch] per poterlo provare su un payload salvato.
  List<VehicleObservation> parse(List<int> bytes, {String? routeId}) =>
      parseSnapshot(bytes, routeId: routeId).matching;
}
