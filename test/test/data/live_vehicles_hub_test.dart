import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/net/gtt_http.dart';
import 'package:gtt_deviazioni/core/sources/vehicles_source.dart';
import 'package:gtt_deviazioni/data/live_vehicles_hub.dart';
import 'package:gtfs_realtime_bindings/gtfs_realtime_bindings.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List _buildFeed(List<(String id, String route)> entries) {
  final msg = FeedMessage(
    header: FeedHeader(gtfsRealtimeVersion: '2.0'),
    entity: [
      for (final (id, route) in entries)
        FeedEntity(
          id: id,
          vehicle: VehiclePosition(
            trip: TripDescriptor(routeId: route, tripId: 'T-$id'),
            vehicle: VehicleDescriptor(id: id),
            position: Position(latitude: 45.07, longitude: 7.68),
          ),
        ),
    ],
  );
  return msg.writeToBuffer();
}

void main() {
  test('scarica una sola volta e raggruppa per linea con coalescing', () async {
    var calls = 0;
    final completer = Completer<http.Response>();
    final mockClient = MockClient((req) {
      calls++;
      return completer.future;
    });
    final hub = LiveVehiclesHub(
      source: VehiclesSource(http: GttHttp(client: mockClient)),
      pollInterval: const Duration(seconds: 60),
    );
    addTearDown(hub.dispose);

    final f1 = hub.refreshNow();
    final f2 = hub.refreshNow();
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);

    completer.complete(
      http.Response.bytes(
        _buildFeed([('V1', '55U'), ('V2', '65U'), ('V3', '55U')]),
        200,
      ),
    );
    await Future.wait([f1, f2]);

    expect(calls, 1);
    expect(hub.totalInFeed, 3);
    expect(hub.feedIsOff, isFalse);
    expect(hub.vehiclesForRoute('55U').map((v) => v.vehicleId), ['V1', 'V3']);
    expect(hub.tracksForRoute('65U').single.vehicleId, 'V2');
    expect(hub.lastUpdated, isNotNull);
    expect(hub.lastError, isNull);
  });

  test('pause e resume gestiscono stato e aggiornamento', () async {
    var calls = 0;
    final mockClient = MockClient((req) async {
      calls++;
      return http.Response.bytes(_buildFeed([('V1', '55U')]), 200);
    });
    final hub = LiveVehiclesHub(
      source: VehiclesSource(http: GttHttp(client: mockClient)),
      pollInterval: const Duration(milliseconds: 50),
    );
    addTearDown(hub.dispose);

    hub.start();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final beforePause = calls;
    expect(beforePause, greaterThanOrEqualTo(1));

    hub.pause();
    expect(hub.isPaused, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(calls, beforePause);

    hub.resume();
    expect(hub.isPaused, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(calls, greaterThan(beforePause));
  });

  test('normalizza suffissi di bacino GTT (3 vs 3U, 72 vs 72U, M1 intatto)',
      () async {
    expect(VehiclesSource.normalizeRouteKey('3U'), '3');
    expect(VehiclesSource.normalizeRouteKey('72U'), '72');
    expect(VehiclesSource.normalizeRouteKey('M1'), 'M1');
    expect(VehiclesSource.normalizeRouteKey('10N'), '10N');

    final mockClient = MockClient(
      (req) async => http.Response.bytes(
        _buildFeed([('V1', '3'), ('V2', '72U')]),
        200,
      ),
    );
    final hub = LiveVehiclesHub(
      source: VehiclesSource(http: GttHttp(client: mockClient)),
      pollInterval: const Duration(seconds: 60),
    );
    addTearDown(hub.dispose);

    await hub.refreshNow();

    expect(hub.vehiclesForRoute('3U').single.vehicleId, 'V1');
    expect(hub.vehiclesForRoute('72').single.vehicleId, 'V2');
    expect(hub.tracksForRoute('3').single.vehicleId, 'V1');
  });
}
