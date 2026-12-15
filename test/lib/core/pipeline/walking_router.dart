import 'dart:convert';

import '../config.dart';
import '../geo/geometry.dart';
import '../geo/polyline.dart';
import '../geo/projection.dart';
import '../net/gtt_http.dart';

/// Un tratto a piedi fra due coordinate, su strada reale o fallback offline.
class WalkingLeg {
  const WalkingLeg({
    required this.points,
    required this.distanceMeters,
    required this.duration,
    this.isFallback = false,
  });

  final List<GeoPoint> points;
  final double distanceMeters;
  final Duration duration;
  final bool isFallback;
}

/// Calcola percorsi pedonali tramite Valhalla (`costing: "pedestrian"`),
/// con cache in memoria e fallback offline su stima rettilinea × 1.25.
class WalkingRouter {
  WalkingRouter({GttHttp? http}) : _http = http ?? GttHttp();

  final GttHttp _http;
  final Map<String, WalkingLeg> _cache = {};

  /// Velocità media a piedi (~4,5 km/h = 1,25 m/s).
  static const walkingSpeedMetersPerSec = 1.25;

  /// Calcola la tratta a piedi tra [from] e [to].
  Future<WalkingLeg> route(GeoPoint from, GeoPoint to) async {
    final straight = from.meters.distanceTo(to.meters);
    if (straight < 40) {
      return WalkingLeg(
        points: [from, to],
        distanceMeters: straight,
        duration: Duration(
          seconds: (straight / walkingSpeedMetersPerSec).round().clamp(15, 60),
        ),
        isFallback: false,
      );
    }

    final key =
        '${from.lat.toStringAsFixed(4)},${from.lon.toStringAsFixed(4)}'
        '->${to.lat.toStringAsFixed(4)},${to.lon.toStringAsFixed(4)}';
    final cached = _cache[key];
    if (cached != null) return cached;

    final leg = await _fetchValhalla(from, to, straight);
    _cache[key] = leg;
    return leg;
  }

  Future<WalkingLeg> _fetchValhalla(
    GeoPoint from,
    GeoPoint to,
    double straightMeters,
  ) async {
    try {
      final body = await _http.postJsonPolite(GttConfig.valhallaUrl, {
        'locations': [
          {'lat': from.lat, 'lon': from.lon, 'type': 'break'},
          {'lat': to.lat, 'lon': to.lon, 'type': 'break'},
        ],
        'costing': 'pedestrian',
        'directions_options': {'units': 'kilometers'},
      });

      final json = jsonDecode(body) as Map<String, dynamic>;
      final trip = json['trip'] as Map<String, dynamic>?;
      final legs = (trip?['legs'] as List?) ?? const [];
      if (legs.isEmpty) return fallback(from, to, straightMeters);

      final points = <GeoPoint>[];
      var totalKm = 0.0;
      var totalSeconds = 0.0;

      for (final rawLeg in legs) {
        if (rawLeg is! Map<String, dynamic>) continue;
        final shape = rawLeg['shape'] as String?;
        if (shape != null && shape.isNotEmpty) {
          // Valhalla codifica le polilinee con precisione 6, non 5.
          final decoded = PolylineCodec.decode(shape, precision: 6);
          points.addAll(points.isEmpty ? decoded : decoded.skip(1));
        }
        final summary = rawLeg['summary'] as Map<String, dynamic>?;
        totalKm += (summary?['length'] as num?)?.toDouble() ?? 0.0;
        totalSeconds += (summary?['time'] as num?)?.toDouble() ?? 0.0;
      }

      if (points.length < 2) {
        return fallback(from, to, straightMeters);
      }

      final meters = totalKm > 0
          ? totalKm * 1000.0
          : Geometry.length(points.map((p) => p.meters).toList());
      final duration = totalSeconds > 0
          ? Duration(seconds: totalSeconds.round())
          : Duration(seconds: (meters / walkingSpeedMetersPerSec).round());

      return WalkingLeg(
        points: points,
        distanceMeters: meters,
        duration: duration,
        isFallback: false,
      );
    } on Object {
      return fallback(from, to, straightMeters);
    }
  }

  /// Stima deterministica offline (distanza in linea d'aria × 1,25).
  static WalkingLeg fallback(
    GeoPoint from,
    GeoPoint to, [
    double? precomputedStraightMeters,
  ]) {
    final straight = precomputedStraightMeters ?? from.meters.distanceTo(to.meters);
    final meters = straight * 1.25;
    final seconds = (meters / walkingSpeedMetersPerSec).round().clamp(30, 7200);
    return WalkingLeg(
      points: [from, to],
      distanceMeters: meters,
      duration: Duration(seconds: seconds),
      isFallback: true,
    );
  }

  void clearCache() => _cache.clear();
}
