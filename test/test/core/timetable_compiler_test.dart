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
}
