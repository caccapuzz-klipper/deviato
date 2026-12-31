import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/routing/timetable_compiler.dart';
import 'package:gtt_deviazioni/core/routing/timetable_data.dart';

void main() {
  test('compila mini-GTFS con Metro M1, frequencies, footpaths e round-trip gzip',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('gtfs_comp_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    File('${tempDir.path}/feed_info.txt')
        .writeAsStringSync('feed_version\n20261215\n');
    File('${tempDir.path}/routes.txt').writeAsStringSync(
      'route_id,route_short_name,route_long_name,route_type,route_color\n'
      'M1U,M1,Fermi - Bengasi,1,CC0000\n'
      '10U,10,XVIII Dicembre - Caio Mario,0,CC9900\n',
    );
    File('${tempDir.path}/stops.txt').writeAsStringSync(
      'stop_id,stop_code,stop_name,stop_lat,stop_lon\n'
      'M_PN,1,METRO PORTA NUOVA,45.0628,7.6789\n'
      'M_PS,2,METRO PORTA SUSA,45.0715,7.6656\n'
      'T_18,40,FERMATA XVIII DICEMBRE,45.0720,7.6660\n'
      'T_PO,41,FERMATA POLITECNICO,45.0620,7.6620\n',
    );
    File('${tempDir.path}/calendar.txt').writeAsStringSync(
      'service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday\n'
      'FER,1,1,1,1,1,0,0\n'
      'FEST,0,0,0,0,0,1,1\n',
    );
    File('${tempDir.path}/trips.txt').writeAsStringSync(
      'route_id,service_id,trip_id,direction_id,trip_headsign\n'
      'M1U,FER,TM1,0,BENGASI\n'
      '10U,FER,T10_1,0,CAIO MARIO\n'
      '10U,FER,T10_2,0,CAIO MARIO\n',
    );
    File('${tempDir.path}/frequencies.txt').writeAsStringSync(
      'trip_id,start_time,end_time,headway_secs\n'
      'TM1,08:00:00,08:12:00,360\n',
    );
    File('${tempDir.path}/stop_times.txt').writeAsStringSync(
      'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n'
      'TM1,08:00:00,08:00:00,M_PS,1\n'
      'TM1,08:03:00,08:03:00,M_PN,2\n'
      'T10_2,08:25:00,08:25:00,T_18,1\n'
      'T10_2,08:33:00,08:33:00,T_PO,2\n'
      'T10_1,08:10:00,08:10:00,T_18,1\n'
      'T10_1,08:18:00,08:18:00,T_PO,2\n',
    );

    final bundle = await const TimetableCompiler().compile(tempDir);
    expect(bundle.feedVersion, '20261215');
    expect(bundle.stops, hasLength(4));

    final m1Pattern = bundle.patterns.firstWhere((p) => p.routeId == 'M1U');
    expect(m1Pattern.isMetro, isTrue);
    // 08:00, 08:06, 08:12 => 3 corse espanse da frequencies.txt
    expect(m1Pattern.trips, hasLength(3));
    expect(m1Pattern.trips[1].departureMinutes.toList(), [486, 489]);

    final t10Pattern = bundle.patterns.firstWhere((p) => p.routeId == '10U');
    expect(t10Pattern.isMetro, isFalse);
    // Ordinate per partenza crescente
    expect(t10Pattern.trips.first.tripId, 'T10_1');
    expect(t10Pattern.trips.last.tripId, 'T10_2');

    // Footpath tra M_PS (Metro) e T_18 (~64 m) deve avere penalità accesso metro
    final idxPs = bundle.stopIndexById['M_PS']!;
    final idx18 = bundle.stopIndexById['T_18']!;
    expect(bundle.stops[idxPs].isMetro, isTrue);
    expect(bundle.stops[idx18].isMetro, isFalse);
    final fp = bundle.footpaths[idxPs].firstWhere((f) => f.toStopIndex == idx18);
    expect(fp.walkSeconds, greaterThanOrEqualTo(120));

    // Round-trip gzip
    final gzBytes = bundle.toGzipBytes();
    final restored = TimetableBundle.fromGzipBytes(gzBytes);
    expect(restored.feedVersion, '20261215');
    expect(restored.patterns, hasLength(2));
    expect(restored.patterns.firstWhere((p) => p.isMetro).trips, hasLength(3));
  });

  test('filtra start_date/end_date di calendar.txt e exception_type 1/2 in calendar_dates.txt',
      () async {
    final tempDir = await Directory.systemTemp.createTemp('gtfs_cal_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    File('${tempDir.path}/routes.txt').writeAsStringSync(
      'route_id,route_short_name,route_long_name,route_type,route_color\n'
      '4U,4,Falchera - Drosso,0,0000CC\n'
      '68U,68,Caffaro - Frejus,3,00CC00\n'
      '90U,90,Scaduta,3,999999\n'
      '91U,91,Futura,3,999999\n'
      '92U,92,Rimossa,3,999999\n',
    );
    File('${tempDir.path}/stops.txt').writeAsStringSync(
      'stop_id,stop_code,stop_name,stop_lat,stop_lon\n'
      'S1,1,Stop A,45.0700,7.6800\n'
      'S2,2,Stop B,45.0650,7.6800\n',
    );
    // Riferimento: 2026-12-29 (martedì), finestra [2026-12-29 .. 2027-01-12]
    File('${tempDir.path}/calendar.txt').writeAsStringSync(
      'service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\n'
      'ATTIVO,1,1,1,1,1,0,0,20261201,20270301\n'
      'SCADUTO,1,1,1,1,1,1,1,20260601,20261220\n'
      'FUTURO,1,1,1,1,1,1,1,20270201,20270601\n'
      'SOLO_SAB_DOM_CANC,0,0,0,0,0,1,1,20261229,20270112\n',
    );
    // Rimozione di sabato 2027-01-02 e 2027-01-09 per SOLO_SAB_DOM_CANC (resta solo domenica).
    // Aggiunta eccezione=1 in finestra (2027-01-01 venerdi) e fuori finestra (2027-02-15).
    File('${tempDir.path}/calendar_dates.txt').writeAsStringSync(
      'service_id,date,exception_type\n'
      'SOLO_SAB_DOM_CANC,20270102,2\n'
      'SOLO_SAB_DOM_CANC,20270109,2\n'
      'EXTRA_IN,20270101,1\n'
      'EXTRA_OUT,20270215,1\n',
    );
    File('${tempDir.path}/trips.txt').writeAsStringSync(
      'route_id,service_id,trip_id,direction_id,trip_headsign\n'
      '4U,ATTIVO,T4,0,A\n'
      '68U,EXTRA_IN,T68,0,A\n'
      '90U,SCADUTO,T90,0,A\n'
      '91U,FUTURO,T91,0,A\n'
      '92U,SOLO_SAB_DOM_CANC,T92,0,A\n'
      '68U,EXTRA_OUT,T68_OUT,0,A\n',
    );
    File('${tempDir.path}/stop_times.txt').writeAsStringSync(
      'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n'
      'T4,08:00:00,08:00:00,S1,1\n'
      'T4,08:10:00,08:10:00,S2,2\n'
      'T68,08:05:00,08:05:00,S1,1\n'
      'T68,08:15:00,08:15:00,S2,2\n'
      'T90,08:10:00,08:10:00,S1,1\n'
      'T90,08:20:00,08:20:00,S2,2\n'
      'T91,08:12:00,08:12:00,S1,1\n'
      'T91,08:22:00,08:22:00,S2,2\n'
      'T92,08:15:00,08:15:00,S1,1\n'
      'T92,08:25:00,08:25:00,S2,2\n'
      'T68_OUT,09:00:00,09:00:00,S1,1\n'
      'T68_OUT,09:10:00,09:10:00,S2,2\n',
    );

    final bundle = await const TimetableCompiler().compile(
      tempDir,
      referenceDate: DateTime(2026, 12, 29),
    );

    final routeIds = bundle.patterns.map((p) => p.routeId).toSet();
    expect(routeIds, containsAll(['4U', '68U', '92U']));
    expect(routeIds.contains('90U'), isFalse);
    expect(routeIds.contains('91U'), isFalse);

    final t68Trips = bundle.patterns.firstWhere((p) => p.routeId == '68U').trips;
    expect(t68Trips.map((t) => t.tripId), ['T68']);

    final t92Trip = bundle.patterns.firstWhere((p) => p.routeId == '92U').trips.single;
    expect(t92Trip.serviceMask & ServiceDayMask.saturday, 0);
    expect(t92Trip.serviceMask & ServiceDayMask.sunday, isNonZero);

    // Verifica bitmask esatta a 14 giorni e round-trip gzip
    expect(bundle.calendarStartDate, DateTime(2026, 12, 29));
    final restored = TimetableBundle.fromGzipBytes(bundle.toGzipBytes());
    expect(restored.calendarStartDate, DateTime(2026, 12, 29));
    final restoredT68 =
        restored.patterns.firstWhere((p) => p.routeId == '68U').trips.single;
    // EXTRA_IN gira solo venerdì 2027-01-01 (offset 3), NON mercoledì 2026-12-30 (offset 1)
    expect(
      restoredT68.runsOnDate(DateTime(2027, 1, 1), restored.calendarStartDate),
      isTrue,
    );
    expect(
      restoredT68.runsOnDate(DateTime(2026, 12, 30), restored.calendarStartDate),
      isFalse,
    );
    // T92: sabato 2027-01-02 rimosso (false), domenica 2027-01-03 attivo (true)
    final restoredT92 =
        restored.patterns.firstWhere((p) => p.routeId == '92U').trips.single;
    expect(
      restoredT92.runsOnDate(DateTime(2027, 1, 2), restored.calendarStartDate),
      isFalse,
    );
    expect(
      restoredT92.runsOnDate(DateTime(2027, 1, 3), restored.calendarStartDate),
      isTrue,
    );
  });
}
