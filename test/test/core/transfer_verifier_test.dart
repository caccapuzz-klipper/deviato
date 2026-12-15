import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/geo/projection.dart';
import 'package:gtt_deviazioni/core/models/transit.dart';
import 'package:gtt_deviazioni/core/net/gtt_http.dart';
import 'package:gtt_deviazioni/core/pipeline/trip_planner.dart';
import 'package:gtt_deviazioni/core/routing/transfer_verifier.dart';
import 'package:gtt_deviazioni/core/sources/trip_updates_gtt.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const s1 = TransitStop(
    id: 'S1',
    code: '10',
    name: 'Martinetto',
    position: GeoPoint(45.080, 7.650),
  );
  const sX = TransitStop(
    id: 'SX',
    code: '11',
    name: 'XVIII Dicembre',
    position: GeoPoint(45.075, 7.670),
  );
  const s2 = TransitStop(
    id: 'S2',
    code: '12',
    name: 'Politecnico',
    position: GeoPoint(45.062, 7.662),
  );
  const l59 = TransitLine(routeId: '59U', shortName: '59', routeType: 3);
  const l59b = TransitLine(routeId: '59BU', shortName: '59/', routeType: 3);
  const l10 = TransitLine(routeId: '10U', shortName: '10', routeType: 0);
  const lm1 = TransitLine(routeId: 'M1U', shortName: 'M1', routeType: 1);

  TripOption makeOption({
    required DateTime dep1,
    required DateTime arr1,
    required DateTime plannedDep2,
    required DateTime plannedArr2,
    bool metroSecondLeg = false,
    List<TransitLine>? altLines2,
  }) {
    return TripOption(
      id: 'opt',
      departureTime: dep1,
      arrivalTime: plannedArr2,
      totalDuration: plannedArr2.difference(dep1),
      totalWalkMeters: 0,
      transfers: 1,
      hasAnyDeviation: false,
      hasSkippedStop: false,
      scoreMinutes: 25,
      legs: [
        TripLeg(
          type: TripLegType.transit,
          duration: arr1.difference(dep1),
          distanceMeters: 1500,
          geometry: [s1.position, sX.position],
          fromStop: s1,
          toStop: sX,
          line: l59,
          alternativeLines: const [l59],
          scheduledDeparture: dep1,
          scheduledArrival: arr1,
        ),
        TripLeg(
          type: TripLegType.transit,
          duration: plannedArr2.difference(arr1),
          waitDuration: plannedDep2.difference(arr1),
          distanceMeters: 1400,
          geometry: [sX.position, s2.position],
          fromStop: sX,
          toStop: s2,
          line: metroSecondLeg ? lm1 : l10,
          alternativeLines: altLines2 ?? [metroSecondLeg ? lm1 : l10],
          scheduledDeparture: plannedDep2,
          scheduledArrival: plannedArr2,
          departureTimeLabel:
              '${plannedDep2.hour.toString().padLeft(2, "0")}:${plannedDep2.minute.toString().padLeft(2, "0")}',
          isMetroStatic: metroSecondLeg,
        ),
      ],
    );
  }

  test('coincidenza comoda da palina in tempo reale aggiorna margine e stato',
      () async {
    final base = DateTime(2026, 12, 15, 12, 0);
    final opt = makeOption(
      dep1: base.add(const Duration(minutes: 5)), // 12:05
      arr1: base.add(const Duration(minutes: 15)), // 12:15 alla palina 11
      plannedDep2: base.add(const Duration(minutes: 19)), // 12:19
      plannedArr2: base.add(const Duration(minutes: 29)), // 12:29
    );

    final client = MockClient((req) async {
      expect(req.url.queryParameters['palina'], '11');
      return http.Response(
        jsonEncode([
          {
            'Linea': '10',
            'Direzione': 'CAIO MARIO',
            'PassaggiRT': ['12:19', '12:29'],
          }
        ]),
        200,
      );
    });

    final verified = await const TransferConnectionVerifier().verifyOption(
      opt,
      tripUpdates: TripUpdatesGttSource(http: GttHttp(client: client)),
      now: base,
    );

    final check = verified.transitLegs[1].transferCheck!;
    expect(check.status, TransferStatus.comfortable);
    expect(check.isRealtime, isTrue);
    expect(check.marginMinutes, 4);
    expect(check.departureLabel, '12:19');
  });

  test('coincidenza stretta (1-2 min) viene segnalata come tight', () async {
    final base = DateTime(2026, 12, 15, 12, 0);
    final opt = makeOption(
      dep1: base.add(const Duration(minutes: 5)),
      arr1: base.add(const Duration(minutes: 15)), // 12:15
      plannedDep2: base.add(const Duration(minutes: 17)), // 12:17
      plannedArr2: base.add(const Duration(minutes: 27)),
    );

    final client = MockClient((req) async => http.Response(
          jsonEncode([
            {
              'Linea': '10',
              'Direzione': 'CAIO MARIO',
              'PassaggiRT': ['12:17'],
            }
          ]),
          200,
        ));

    final verified = await const TransferConnectionVerifier().verifyOption(
      opt,
      tripUpdates: TripUpdatesGttSource(http: GttHttp(client: client)),
      now: base,
    );

    final check = verified.transitLegs[1].transferCheck!;
    expect(check.status, TransferStatus.tight);
    expect(check.marginMinutes, 2);
  });

  test('coincidenza persa aggancia il passaggio successivo e aggiorna arrivo finale',
      () async {
    final base = DateTime(2026, 12, 15, 12, 0);
    final opt = makeOption(
      dep1: base.add(const Duration(minutes: 5)),
      arr1: base.add(const Duration(minutes: 15)), // 12:15
      plannedDep2: base.add(const Duration(minutes: 18)), // 12:18 persa
      plannedArr2: base.add(const Duration(minutes: 28)), // 12:28 (10 min corsa)
    );

    final client = MockClient((req) async => http.Response(
          jsonEncode([
            {
              'Linea': '10',
              'Direzione': 'CAIO MARIO',
              // 12:18 non c'è più: il prossimo passaggio utile è 12:26 (+8 min)
              'PassaggiRT': ['12:14', '12:26'],
            }
          ]),
          200,
        ));

    final verified = await const TransferConnectionVerifier().verifyOption(
      opt,
      tripUpdates: TripUpdatesGttSource(http: GttHttp(client: client)),
      now: base,
    );

    final leg2 = verified.transitLegs[1];
    expect(leg2.transferCheck!.status, TransferStatus.missed);
    expect(leg2.transferCheck!.departureLabel, '12:26');
    expect(leg2.departureTimeLabel, '12:26');
    expect(verified.arrivalTime, base.add(const Duration(minutes: 36)));
  });

  test('Metro M1 resta scheduledOnly senza interrogare la palina API',
      () async {
    var apiCalls = 0;
    final client = MockClient((req) async {
      apiCalls++;
      return http.Response('[]', 200);
    });

    final base = DateTime(2026, 12, 15, 12, 0);
    final opt = makeOption(
      dep1: base.add(const Duration(minutes: 5)),
      arr1: base.add(const Duration(minutes: 15)),
      plannedDep2: base.add(const Duration(minutes: 19)),
      plannedArr2: base.add(const Duration(minutes: 25)),
      metroSecondLeg: true,
    );

    final verified = await const TransferConnectionVerifier().verifyOption(
      opt,
      tripUpdates: TripUpdatesGttSource(http: GttHttp(client: client)),
      now: base,
    );

    expect(apiCalls, 0);
    final check = verified.transitLegs[1].transferCheck!;
    expect(check.status, TransferStatus.scheduledOnly);
    expect(check.isRealtime, isFalse);
  });

  test('abbina qualsiasi linea alternativa raggruppata (59 / 59/) alla palina di cambio',
      () async {
    final base = DateTime(2026, 12, 15, 12, 0);
    final opt = makeOption(
      dep1: base.add(const Duration(minutes: 5)),
      arr1: base.add(const Duration(minutes: 15)),
      plannedDep2: base.add(const Duration(minutes: 20)),
      plannedArr2: base.add(const Duration(minutes: 30)),
      altLines2: const [l59, l59b],
    );

    final client = MockClient((req) async => http.Response(
          jsonEncode([
            {
              'Linea': '59/',
              'Direzione': 'VALLETTE',
              'PassaggiRT': ['12:18'],
            }
          ]),
          200,
        ));

    final verified = await const TransferConnectionVerifier().verifyOption(
      opt,
      tripUpdates: TripUpdatesGttSource(http: GttHttp(client: client)),
      now: base,
    );

    final check = verified.transitLegs[1].transferCheck!;
    expect(check.lineName, '59/');
    expect(check.departureLabel, '12:18');
    expect(check.status, TransferStatus.comfortable);
  });

  test('scarta coincidenza impossibile (es. 72 alle 16:57 -> 10 alle 16:59)',
      () async {
    final now = DateTime(2026, 12, 15, 16, 52);
    const l72 = TransitLine(routeId: '72U', shortName: '72', routeType: 3);
    // Linea 72 passa tra 5 min (16:57) con tratta da 4.2 km -> ~17 min di viaggio -> arrivo ~17:14.
    const leg1 = TripLeg(
      type: TripLegType.transit,
      duration: Duration(minutes: 22), // 5 wait + 17 ride
      waitDuration: Duration(minutes: 5),
      distanceMeters: 4200,
      geometry: [GeoPoint(45.08, 7.65), GeoPoint(45.07, 7.67)],
      fromStop: s1,
      toStop: sX,
      line: l72,
    );
    const leg2 = TripLeg(
      type: TripLegType.transit,
      duration: Duration(minutes: 10),
      distanceMeters: 2000,
      geometry: [GeoPoint(45.07, 7.67), GeoPoint(45.06, 7.66)],
      fromStop: sX,
      toStop: s2,
      line: l10,
    );
    final opt = TripOption(
      id: '72-10-impossible-check',
      legs: const [leg1, leg2],
      totalDuration: const Duration(minutes: 32),
      totalWalkMeters: 0,
      transfers: 1,
      hasAnyDeviation: false,
      hasSkippedStop: false,
      scoreMinutes: 37,
      departureTime: now,
    );

    final client = MockClient((req) async => http.Response(
          jsonEncode([
            {
              'Linea': '10',
              'Direzione': 'CAIO MARIO',
              // 16:59 è impossibile se parti alle 16:57 su una tratta da 17 min! Deve prendere 17:18.
              'PassaggiRT': ['16:59', '17:18'],
            }
          ]),
          200,
        ));

    final verified = await const TransferConnectionVerifier().verifyOption(
      opt,
      tripUpdates: TripUpdatesGttSource(http: GttHttp(client: client)),
      now: now,
    );

    final check = verified.transitLegs[1].transferCheck!;
    expect(check.departureLabel, '17:18');
    expect(check.estimatedArrivalAtTransfer, DateTime(2026, 12, 15, 17, 14));
  });
}
