import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/geo/projection.dart';
import 'package:gtt_deviazioni/core/routing/raptor_router.dart';
import 'package:gtt_deviazioni/core/routing/realtime_overlay.dart';
import 'package:gtt_deviazioni/core/routing/timetable_data.dart';

void main() {
  // Rete sintetica (fermate distanziate ~1.5–2.2 km per evitare scorciatoie a piedi):
  // S0 (Origine: 45.0800, 7.6500)
  //   -> Linea 59 e Linea 59/ -> S1 (45.0750, 7.6700) [~1.7 km]
  //   -> Linea 10 (tram) -> S2 (45.0620, 7.6780) [~1.6 km]
  //   -> Metro M1 (route_type=1) -> S3 (45.0420, 7.6700, Destinazione) [~2.3 km]
  // S0_alt (45.0804, 7.6504): fermata alternativa se S0 è sospesa.
  final stops = [
    const TimetableStop(
        index: 0, id: 'S0', code: '10', name: 'Martinetto', lat: 45.0800, lon: 7.6500),
    const TimetableStop(
        index: 1, id: 'S1', code: '11', name: 'XVIII Dicembre', lat: 45.0750, lon: 7.6700),
    const TimetableStop(
        index: 2, id: 'S2', code: '12', name: 'Porta Nuova', lat: 45.0620, lon: 7.6780),
    const TimetableStop(
        index: 3, id: 'S3', code: '13', name: 'Lingotto', lat: 45.0420, lon: 7.6700, isMetro: true),
    const TimetableStop(
        index: 4, id: 'S0_alt', code: '14', name: 'Regina Margherita', lat: 45.0804, lon: 7.6504),
  ];

  TimetableBundle buildBundle() {
    final footpaths = List.generate(stops.length, (_) => <Footpath>[]);
    // S0 <-> S0_alt 60m
    footpaths[0].add(const Footpath(toStopIndex: 4, walkSeconds: 50, distanceMeters: 60));
    footpaths[4].add(const Footpath(toStopIndex: 0, walkSeconds: 50, distanceMeters: 60));

    return TimetableBundle(
      feedVersion: '20261215',
      generatedAt: DateTime(2026, 12, 15, 8, 0),
      stops: stops,
      footpaths: footpaths,
      patterns: [
        // 59: S0 -> S1 (ogni 20 min: 08:10, 08:30, 08:50)
        TimetablePattern(
          patternId: '59U:0:0',
          routeId: '59U',
          shortName: '59',
          routeType: 3,
          directionId: 0,
          headsign: 'CENTRO',
          stopIndices: const [0, 1],
          trips: [
            TimetableTrip(
              tripId: '59_1',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [490, 496],
              arrivalMinutes: const [490, 496],
            ),
            TimetableTrip(
              tripId: '59_2',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [510, 516],
              arrivalMinutes: const [510, 516],
            ),
            TimetableTrip(
              tripId: '59_3',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [530, 536],
              arrivalMinutes: const [530, 536],
            ),
          ],
        ),
        // 59/: S0 -> S1 quasi negli stessi orari (08:12, 08:32) -> raggruppamento 59 / 59/
        TimetablePattern(
          patternId: '59BU:0:1',
          routeId: '59BU',
          shortName: '59/',
          routeType: 3,
          directionId: 0,
          headsign: 'CENTRO',
          stopIndices: const [0, 1],
          trips: [
            TimetableTrip(
              tripId: '59B_1',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [492, 496],
              arrivalMinutes: const [492, 496],
            ),
            TimetableTrip(
              tripId: '59B_2',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [512, 518],
              arrivalMinutes: const [512, 518],
            ),
          ],
        ),
        // 59_alt da S0_alt -> S1 (08:15 -> 08:21)
        TimetablePattern(
          patternId: '59ALT:0:2',
          routeId: '59ALT',
          shortName: '59A',
          routeType: 3,
          directionId: 0,
          headsign: 'CENTRO',
          stopIndices: const [4, 1],
          trips: [
            TimetableTrip(
              tripId: '59A_1',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [495, 501],
              arrivalMinutes: const [495, 501],
            ),
          ],
        ),
        // 10: S1 -> S2 (08:18->08:25, 08:28->08:35, 08:40->08:47)
        TimetablePattern(
          patternId: '10U:0:3',
          routeId: '10U',
          shortName: '10',
          routeType: 0,
          directionId: 0,
          headsign: 'CAIO MARIO',
          stopIndices: const [1, 2],
          trips: [
            TimetableTrip(
              tripId: '10_1',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [498, 505],
              arrivalMinutes: const [498, 505],
            ),
            TimetableTrip(
              tripId: '10_2',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [508, 515],
              arrivalMinutes: const [508, 515],
            ),
            TimetableTrip(
              tripId: '10_3',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [520, 527],
              arrivalMinutes: const [520, 527],
            ),
          ],
        ),
        // Metro M1: S2 -> S3 (08:27->08:31, 08:38->08:42, 08:50->08:54)
        TimetablePattern(
          patternId: 'M1U:0:4',
          routeId: 'M1U',
          shortName: 'M1',
          routeType: 1,
          directionId: 0,
          headsign: 'BENGASI',
          stopIndices: const [2, 3],
          trips: [
            TimetableTrip(
              tripId: 'M1_1',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [507, 511],
              arrivalMinutes: const [507, 511],
            ),
            TimetableTrip(
              tripId: 'M1_2',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [518, 522],
              arrivalMinutes: const [518, 522],
            ),
            TimetableTrip(
              tripId: 'M1_3',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [530, 534],
              arrivalMinutes: const [530, 534],
            ),
          ],
        ),
      ],
    );
  }

  test('pianifica percorso a 2 cambi (3 mezzi) con Metro M1 statica e raggruppamento 59 / 59/',
      () {
    final bundle = buildBundle();
    final options = const RaptorRouter().route(
      RaptorQuery(
        origin: const GeoPoint(45.0800, 7.6500),
        destination: const GeoPoint(45.0420, 7.6700),
        time: DateTime(2026, 12, 15, 8, 5),
        maxTransfers: 2,
      ),
      timetable: bundle,
    );

    expect(options, isNotEmpty);
    final best = options.first;
    expect(best.transfers, 2);
    expect(best.transitLegs, hasLength(3));

    // Prima tratta raggruppa 59 e 59/ e calcola frequenza (20 min)
    final leg1 = best.transitLegs[0];
    expect(leg1.alternativeLines.map((l) => l.shortName), containsAll(['59', '59/']));
    expect(leg1.frequencyMinutes, 20);

    // Coincidenza corretta: 59 arriva alle 08:16 (496) + minTransfer 2 min = 08:18 -> 10_1 (498) -> arriva 08:25 (505)
    expect(best.transitLegs[1].line?.shortName, '10');
    expect(best.transitLegs[1].departureTimeLabel, '08:18');

    // Coincidenza Metro M1: 10 arriva 08:25 + 2 min = 08:27 -> M1_1 (507) -> arriva 08:31 (511)
    // Metro deve risultare sempre statica (isMetroStatic == true, isRealtime == false)
    final metroLeg = best.transitLegs[2];
    expect(metroLeg.line?.shortName, 'M1');
    expect(metroLeg.isMetroStatic, isTrue);
    expect(metroLeg.isRealtime, isFalse);
    expect(metroLeg.departureTimeLabel, '08:27');
  });

  test('ritardo GTFS-RT fa perdere la coincidenza stretta e seleziona corsa successiva, ma non altera Metro M1',
      () {
    final bundle = buildBundle();
    // 59_1 in ritardo di 4 minuti (arriva a S1 alle 08:20 invece che 08:16) -> perde 10_1 (08:18) e prende 10_2 (08:28)
    // Inoltre mettiamo un finto ritardo su M1_2 che DEVE essere ignorato perché la Metro è statica!
    final overlay = RealtimeDelayOverlay(
      tripDelaysSec: const {
        '59_1': 240,
        '59B_1': 240,
        'M1_2': 600,
      },
      stopDelaysByTrip: const {},
      cancelledTripIds: const {},
      fetchedAt: DateTime(2026, 12, 15, 8, 5),
    );

    final options = const RaptorRouter().route(
      RaptorQuery(
        origin: const GeoPoint(45.0800, 7.6500),
        destination: const GeoPoint(45.0420, 7.6700),
        time: DateTime(2026, 12, 15, 8, 5),
        maxTransfers: 2,
      ),
      timetable: bundle,
      realtime: overlay,
    );

    expect(options, isNotEmpty);
    final opt = options.first;
    // Se sceglie 59_1 con +4 min (08:14->08:20), prende 10_2 (08:28->08:35) e M1_2 (08:38->08:42);
    // oppure prende 59B_1 (08:12->08:18, che ha solo 0 min buffer quindi non prende 10_1 delle 08:18).
    // In entrambi i casi non deve mai usare 10_1 con arrivo >= 08:17!
    final leg10 = opt.transitLegs[1];
    expect(leg10.departureTimeLabel, '08:28');

    final metroLeg = opt.transitLegs[2];
    expect(metroLeg.isMetroStatic, isTrue);
    expect(metroLeg.isRealtime, isFalse);
    expect(metroLeg.departureTimeLabel, '08:38');
  });

  test('evita fermata sospesa S0 scegliendo fermata alternativa S0_alt', () {
    final bundle = buildBundle();
    final deviations = NetworkDeviationsSummary(
      feedVersion: '20261215',
      generatedAt: DateTime(2026, 12, 15, 8, 0),
      byRoute: const {
        '59U': RouteDeviationSummary(
          routeId: '59U',
          hasActiveDeviation: true,
          suspendedStopIds: {'S0'},
        ),
        '59BU': RouteDeviationSummary(
          routeId: '59BU',
          hasActiveDeviation: true,
          suspendedStopIds: {'S0'},
        ),
      },
    );

    final options = const RaptorRouter().route(
      RaptorQuery(
        origin: const GeoPoint(45.0800, 7.6500),
        destination: const GeoPoint(45.0420, 7.6700),
        time: DateTime(2026, 12, 15, 8, 5),
        maxTransfers: 2,
      ),
      timetable: bundle,
      deviations: deviations,
    );

    expect(options, isNotEmpty);
    final firstTransit = options.first.transitLegs.first;
    expect(firstTransit.fromStop?.id, 'S0_alt');
    expect(firstTransit.line?.shortName, '59A');
  });

  test('supporta modalità arriveBy rispettando orario limite di arrivo', () {
    final bundle = buildBundle();
    final options = const RaptorRouter().route(
      RaptorQuery(
        origin: const GeoPoint(45.0800, 7.6500),
        destination: const GeoPoint(45.0420, 7.6700),
        time: DateTime(2026, 12, 15, 8, 35),
        timeMode: QueryTimeMode.arriveBy,
        maxTransfers: 2,
      ),
      timetable: bundle,
    );

    expect(options, isNotEmpty);
    expect(
      options.first.arrivalTime!.isBefore(DateTime(2026, 12, 15, 8, 36)),
      isTrue,
    );
  });

  test('mantiene la Metro M1 anche con oltre 25 fermate bus più vicine', () {
    final manyStops = <TimetableStop>[];
    for (var i = 0; i < 30; i++) {
      // 30 fermate bus entro 250m dall'origine e dalla destinazione (non collegate).
      manyStops.add(TimetableStop(
        index: i,
        id: 'BUS_$i',
        code: 'B$i',
        name: 'Bus Stop $i',
        lat: 45.0700 + (i * 0.00005),
        lon: 7.6800,
      ));
    }
    // Due stazioni Metro a ~900m (oltre le 25 fermate bus più vicine).
    manyStops.add(const TimetableStop(
      index: 30,
      id: 'M_A',
      code: 'MA',
      name: 'Metro Origine',
      lat: 45.0620,
      lon: 7.6800,
      isMetro: true,
    ));
    manyStops.add(const TimetableStop(
      index: 31,
      id: 'M_B',
      code: 'MB',
      name: 'Metro Destinazione',
      lat: 45.0420,
      lon: 7.6800,
      isMetro: true,
    ));

    final bundle = TimetableBundle(
      feedVersion: '20261215',
      generatedAt: DateTime(2026, 12, 15, 8, 0),
      stops: manyStops,
      footpaths: List.generate(manyStops.length, (_) => <Footpath>[]),
      patterns: [
        TimetablePattern(
          patternId: 'M1:0:0',
          routeId: 'METROU',
          shortName: 'M1',
          routeType: 1,
          directionId: 0,
          headsign: 'BENGASI',
          stopIndices: const [30, 31],
          trips: [
            TimetableTrip(
              tripId: 'M1_1',
              serviceMask: ServiceDayMask.all,
              departureMinutes: const [500, 505],
              arrivalMinutes: const [500, 505],
            ),
          ],
        ),
      ],
    );

    final options = const RaptorRouter().route(
      RaptorQuery(
        origin: const GeoPoint(45.0700, 7.6800),
        destination: const GeoPoint(45.0420, 7.6800),
        time: DateTime(2026, 12, 15, 8, 0),
      ),
      timetable: bundle,
    );

    expect(options, isNotEmpty);
    expect(options.first.transitLegs.first.line?.shortName, 'M1');
  });
}
