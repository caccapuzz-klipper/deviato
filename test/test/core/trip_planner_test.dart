import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/deviation_service.dart';
import 'package:gtt_deviazioni/core/geo/projection.dart';
import 'package:gtt_deviazioni/core/models/notice.dart';
import 'package:gtt_deviazioni/core/models/transit.dart';
import 'package:gtt_deviazioni/core/net/gtt_http.dart';
import 'package:gtt_deviazioni/core/pipeline/stop_impact.dart';
import 'package:gtt_deviazioni/core/pipeline/stop_search.dart';
import 'package:gtt_deviazioni/core/pipeline/trip_planner.dart';
import 'package:gtt_deviazioni/core/pipeline/walking_router.dart';
import 'package:gtt_deviazioni/core/sources/trip_updates_gtt.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const origin = GeoPoint(45.0600, 7.6700);
  const dest = GeoPoint(45.0800, 7.6900);

  const l4 = TransitLine(routeId: '4U', shortName: '4', routeType: 0);
  const l15 = TransitLine(routeId: '15U', shortName: '15', routeType: 0);
  const l55 = TransitLine(routeId: '55U', shortName: '55', routeType: 3);

  const stopO4 = TransitStop(
    id: 'O4',
    code: '40',
    name: 'Partenza 4',
    position: GeoPoint(45.0605, 7.6705),
  );
  const stopMidA = TransitStop(
    id: 'M1',
    code: '101',
    name: 'Scambio Centro',
    position: GeoPoint(45.0700, 7.6800),
  );
  const stopD4 = TransitStop(
    id: 'D4',
    code: '41',
    name: 'Arrivo 4',
    position: GeoPoint(45.0795, 7.6895),
  );

  const stopO15 = TransitStop(
    id: 'O15',
    code: '150',
    name: 'Partenza 15',
    position: GeoPoint(45.0608, 7.6708),
  );
  const stopD15 = TransitStop(
    id: 'D15',
    code: '151',
    name: 'Arrivo 15',
    position: GeoPoint(45.0792, 7.6892),
  );

  const stopO55 = TransitStop(
    id: 'O55',
    code: '550',
    name: 'Partenza 55',
    position: GeoPoint(45.0610, 7.6702),
  );
  const stopD55 = TransitStop(
    id: 'D55',
    code: '551',
    name: 'Arrivo 55',
    position: GeoPoint(45.0790, 7.6890),
  );

  RouteShape makeShape(TransitLine line, List<TransitStop> stops) => RouteShape(
        shapeId: '${line.routeId}:0',
        routeId: line.routeId,
        directionId: 0,
        headsign: 'CAPOLINEA',
        points: [for (final s in stops) s.position],
        stops: stops,
        tripCount: 100,
      );

  test('trova percorso diretto 0 cambi e preferisce linea regolare su linea deviata',
      () async {
    final indice = IndiceFermate(
      feed: '20261215',
      capolinea: const {},
      fermate: [
        FermataCercabile(
            stop: stopO4, passaggi: const [(routeId: '4U', directionId: 0)]),
        FermataCercabile(
            stop: stopD4, passaggi: const [(routeId: '4U', directionId: 0)]),
        FermataCercabile(
            stop: stopO15, passaggi: const [(routeId: '15U', directionId: 0)]),
        FermataCercabile(
            stop: stopD15, passaggi: const [(routeId: '15U', directionId: 0)]),
      ],
    );

    final shape4 = makeShape(l4, [stopO4, stopD4]);
    final shape15 = makeShape(l15, [stopO15, stopD15]);

    final statuses = <String, LineStatus>{
      '4U': LineStatus(
        line: l4,
        shape: shape4,
        checkedAt: DateTime(2026, 12, 15, 11, 0),
        reports: [
          DeviationReport(
            notice: const RawNotice(
              id: 'dev4',
              source: NoticeSource.gtfsRtAlert,
              text: 'Deviazione linea 4.',
              sourceUrl: '',
            ),
            shape: shape4,
            confidence: Confidence.confermata,
            impact: const StopImpactResult(
              impacts: [
                StopImpact(stop: stopO4, status: StopStatus.served),
                StopImpact(stop: stopD4, status: StopStatus.served),
              ],
              affectedFromMeters: 0,
              affectedToMeters: 100,
            ),
          ),
        ],
      ),
      '15U': LineStatus(
        line: l15,
        shape: shape15,
        checkedAt: DateTime(2026, 12, 15, 11, 0),
        reports: const [],
      ),
    };

    final options = await const TripPlanner().plan(
      origin: origin,
      destination: dest,
      indice: indice,
      allLines: const [l4, l15],
      statuses: statuses,
    );

    expect(options, isNotEmpty);
    expect(options.first.transfers, 0);
    expect(options.first.transitLegs.single.line?.routeId, '15U');
    expect(options.first.hasAnyDeviation, isFalse);

    final devOpt =
        options.firstWhere((o) => o.transitLegs.single.line?.routeId == '4U');
    expect(devOpt.hasAnyDeviation, isTrue);
    expect(devOpt.hasSkippedStop, isFalse);
  });

  test('penalizza pesantemente fermata sospesa rispetto a linea alternativa',
      () async {
    final indice = IndiceFermate(
      feed: '20261215',
      capolinea: const {},
      fermate: [
        FermataCercabile(
            stop: stopO4, passaggi: const [(routeId: '4U', directionId: 0)]),
        FermataCercabile(
            stop: stopD4, passaggi: const [(routeId: '4U', directionId: 0)]),
        FermataCercabile(
            stop: stopO55, passaggi: const [(routeId: '55U', directionId: 0)]),
        FermataCercabile(
            stop: stopD55, passaggi: const [(routeId: '55U', directionId: 0)]),
      ],
    );

    final shape4 = makeShape(l4, [stopO4, stopD4]);
    final statuses = <String, LineStatus>{
      '4U': LineStatus(
        line: l4,
        shape: shape4,
        checkedAt: DateTime(2026, 12, 15, 11, 0),
        reports: [
          DeviationReport(
            notice: const RawNotice(
              id: 'susp4',
              source: NoticeSource.gtfsRtAlert,
              text: 'Fermata 40 sospesa.',
              sourceUrl: '',
            ),
            shape: shape4,
            confidence: Confidence.confermata,
            impact: const StopImpactResult(
              impacts: [
                StopImpact(stop: stopO4, status: StopStatus.declaredSuspended),
              ],
              affectedFromMeters: 0,
              affectedToMeters: 100,
            ),
          ),
        ],
      ),
    };

    final options = await const TripPlanner().plan(
      origin: origin,
      destination: dest,
      indice: indice,
      allLines: const [l4, l55],
      statuses: statuses,
    );

    expect(options.first.transitLegs.single.line?.routeId, '55U');
    final skippedOpt =
        options.firstWhere((o) => o.transitLegs.single.line?.routeId == '4U');
    expect(skippedOpt.hasSkippedStop, isTrue);
  });

  test('pianifica percorso con 1 cambio quando non esiste linea diretta',
      () async {
    final indice = IndiceFermate(
      feed: '20261215',
      capolinea: const {},
      fermate: [
        FermataCercabile(
            stop: stopO4, passaggi: const [(routeId: '4U', directionId: 0)]),
        FermataCercabile(
          stop: stopMidA,
          passaggi: const [
            (routeId: '4U', directionId: 0),
            (routeId: '55U', directionId: 0),
          ],
        ),
        FermataCercabile(
            stop: stopD55, passaggi: const [(routeId: '55U', directionId: 0)]),
      ],
    );

    final options = await const TripPlanner().plan(
      origin: origin,
      destination: dest,
      indice: indice,
      allLines: const [l4, l55],
      statuses: const {},
    );

    expect(options, isNotEmpty);
    expect(options.first.transfers, 1);
    expect(
      options.first.transitLegs.map((l) => l.line?.routeId).toList(),
      ['4U', '55U'],
    );
  });

  test('include opzione solo a piedi per brevi distanze e arricchisce tempi reali',
      () async {
    const closeOrigin = GeoPoint(45.0600, 7.6700);
    const closeDest = GeoPoint(45.0670, 7.6760);
    final indice = IndiceFermate(
      feed: '20261215',
      capolinea: const {},
      fermate: [
        FermataCercabile(
            stop: stopO4, passaggi: const [(routeId: '4U', directionId: 0)]),
        FermataCercabile(
          stop: const TransitStop(
            id: 'Dclose',
            code: '42',
            name: 'Arrivo Vicino',
            position: GeoPoint(45.0668, 7.6758),
          ),
          passaggi: const [(routeId: '4U', directionId: 0)],
        ),
      ],
    );

    final client = MockClient((req) async {
      if (req.url.toString().contains('palina')) {
        return http.Response(
          jsonEncode([
            {
              'Linea': '4',
              'Direzione': 'CAPOLINEA',
              'PassaggiRT': ['11:03'],
            }
          ]),
          200,
        );
      }
      return http.Response('offline', 503);
    });
    final gttHttp = GttHttp(client: client);

    final options = await const TripPlanner().plan(
      origin: closeOrigin,
      destination: closeDest,
      indice: indice,
      allLines: const [l4],
      statuses: const {},
      tripUpdates: TripUpdatesGttSource(http: gttHttp),
      walkingRouter: WalkingRouter(http: gttHttp),
      now: DateTime(2026, 12, 15, 11, 0),
    );

    expect(options.any((o) => o.isPureWalk), isTrue);
    final transitOpt = options.firstWhere((o) => !o.isPureWalk);
    expect(transitOpt.transitLegs.single.isRealtime, isTrue);
    expect(transitOpt.transitLegs.single.waitDuration, const Duration(minutes: 3));
  });
}
