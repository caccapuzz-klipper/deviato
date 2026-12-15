import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/geo/projection.dart';
import 'package:gtt_deviazioni/core/models/transit.dart';
import 'package:gtt_deviazioni/core/net/gtt_http.dart';
import 'package:gtt_deviazioni/core/pipeline/place_search.dart';
import 'package:gtt_deviazioni/core/pipeline/stop_search.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final indice = IndiceFermate(
    feed: '20261215',
    capolinea: const {},
    fermate: [
      FermataCercabile(
        stop: const TransitStop(
          id: 'S40',
          code: '40',
          name: 'Fermata 40 - PORTA NUOVA',
          position: GeoPoint(45.0628, 7.6789),
        ),
        passaggi: const [(routeId: '4U', directionId: 0)],
      ),
    ],
  );

  test('unisce fermate locali e risultati Photon senza passare lang=it', () async {
    Uri? requestedUri;
    final client = MockClient((req) async {
      requestedUri = req.url;
      return http.Response(
        jsonEncode({
          'features': [
            {
              'geometry': {
                'coordinates': [7.6869, 45.0703],
              },
              'properties': {
                'osm_id': 12345,
                'name': 'Piazza Castello',
                'city': 'Torino',
                'osm_value': 'square',
              },
            },
            // Fuori dal bacino GTT: deve essere filtrato
            {
              'geometry': {
                'coordinates': [12.4964, 41.9028],
              },
              'properties': {
                'osm_id': 99999,
                'name': 'Piazza Castello Roma',
                'city': 'Roma',
              },
            },
          ],
        }),
        200,
      );
    });

    final service = PlaceSearchService(http: GttHttp(client: client));
    final results = await service.search('porta', fermate: indice);

    expect(requestedUri, isNotNull);
    expect(requestedUri!.queryParameters.containsKey('lang'), isFalse);
    expect(results.first.kind, PlaceKind.stop);
    expect(results.first.title, 'Porta Nuova');
    expect(results.any((p) => p.title == 'Piazza Castello'), isTrue);
    expect(results.any((p) => p.title == 'Piazza Castello Roma'), isFalse);
  });

  test('offline degrada alle sole fermate locali senza errori', () async {
    final client = MockClient((req) async => http.Response('offline', 503));
    final service = PlaceSearchService(http: GttHttp(client: client));

    final results = await service.search('porta', fermate: indice);
    expect(results, hasLength(1));
    expect(results.single.kind, PlaceKind.stop);
    expect(results.single.stop?.code, '40');
  });
}
