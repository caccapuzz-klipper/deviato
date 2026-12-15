import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/geo/polyline.dart';
import 'package:gtt_deviazioni/core/geo/projection.dart';
import 'package:gtt_deviazioni/core/net/gtt_http.dart';
import 'package:gtt_deviazioni/core/pipeline/walking_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const from = GeoPoint(45.0628, 7.6789);
  const to = GeoPoint(45.0703, 7.6869);

  test('decodifica polilinea Valhalla a precisione 6 e usa cache', () async {
    var calls = 0;
    final encoded = PolylineCodec.encode(
      const [from, GeoPoint(45.0665, 7.6825), to],
      precision: 6,
    );

    final client = MockClient((req) async {
      calls++;
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['costing'], 'pedestrian');
      return http.Response(
        jsonEncode({
          'trip': {
            'legs': [
              {
                'shape': encoded,
                'summary': {'length': 1.05, 'time': 780},
              },
            ],
          },
        }),
        200,
      );
    });

    final router = WalkingRouter(http: GttHttp(client: client));
    final leg1 = await router.route(from, to);
    final leg2 = await router.route(from, to);

    expect(calls, 1);
    expect(leg1.isFallback, isFalse);
    expect(leg1.points, hasLength(3));
    expect(leg1.points.first.lat, closeTo(from.lat, 1e-5));
    expect(leg1.distanceMeters, closeTo(1050, 1));
    expect(leg1.duration, const Duration(seconds: 780));
    expect(leg2.distanceMeters, leg1.distanceMeters);
  });

  test('fallback deterministico offline', () async {
    final client = MockClient((req) async => http.Response('err', 500));
    final router = WalkingRouter(http: GttHttp(client: client));

    final leg = await router.route(from, to);
    expect(leg.isFallback, isTrue);
    expect(leg.points, [from, to]);
    expect(leg.distanceMeters, greaterThan(800));
    expect(leg.duration.inMinutes, greaterThan(5));
  });
}
