import 'dart:convert';
import 'dart:io';

import '../geo/projection.dart';
import '../gtfs/csv.dart';
import '../models/transit.dart';
import 'timetable_data.dart';

/// Compila i file GTFS estratti (`routes.txt`, `stops.txt`, `calendar.txt`,
/// `calendar_dates.txt`, `trips.txt`, `stop_times.txt`, `frequencies.txt`)
/// in un [TimetableBundle] compatto pronto per RAPTOR.
///
/// Include esplicitamente la Metro (`route_type == 1`) con gli orari statici
/// completi (espandendo anche `frequencies.txt` se presente).
class TimetableCompiler {
  const TimetableCompiler({
    this.maxFootpathMeters = 400.0,
    this.walkSpeedMetersPerSec = 1.25,
    this.metroAccessPenaltySeconds = 90,
  });

  final double maxFootpathMeters;
  final double walkSpeedMetersPerSec;
  final int metroAccessPenaltySeconds;

  Future<TimetableBundle> compile(
    Directory gtfsDir, {
    DateTime? generatedAt,
  }) async {
    final feedVersion = await _readFeedVersion(gtfsDir);
    final routes = await _readRoutes(gtfsDir);
    final rawStops = await _readStops(gtfsDir);
    final serviceMasks = await _readServiceMasks(gtfsDir);
    final tripsMeta = await _readTrips(gtfsDir, routes);
    final frequencies = await _readFrequencies(gtfsDir);
    final stopTimes = await _readStopTimes(gtfsDir, tripsMeta.keys.toSet());

    // Individua quali fermate appartengono a linee Metro (route_type == 1)
    // e quali fermate sono effettivamente servite da almeno una corsa.
    final metroStopIds = <String>{};
    final usedStopIds = <String>{};

    // Chiave: "routeId|dir|stopId1,stopId2,..."
    final patternGroups = <String, _PatternBuilder>{};

    void addTripToPattern(
      _TripMeta meta,
      String tripId,
      List<String> stopIds,
      List<int> arrMins,
      List<int> depMins,
    ) {
      if (stopIds.length < 2) return;
      final isMetro = routes[meta.routeId]?.routeType == 1;
      for (final sid in stopIds) {
        usedStopIds.add(sid);
        if (isMetro) metroStopIds.add(sid);
      }
      final mask = serviceMasks[meta.serviceId] ?? ServiceDayMask.all;
      final key = '${meta.routeId}|${meta.directionId}|${stopIds.join(",")}';
      final group = patternGroups.putIfAbsent(
        key,
        () => _PatternBuilder(
          patternId: '${meta.routeId}:${meta.directionId}:${patternGroups.length}',
          line: routes[meta.routeId]!,
          directionId: meta.directionId,
          headsign: meta.headsign,
          stopIds: stopIds,
        ),
      );
      group.trips.add(
        TimetableTrip(
          tripId: tripId,
          serviceMask: mask,
          departureMinutes: depMins,
          arrivalMinutes: arrMins,
        ),
      );
    }

    for (final entry in stopTimes.entries) {
      final tripId = entry.key;
      final meta = tripsMeta[tripId];
      if (meta == null) continue;
      final rows = entry.value;
      if (rows.length < 2) continue;

      rows.sort((a, b) => a.seq.compareTo(b.seq));
      final stopIds = <String>[];
      final arrMins = <int>[];
      final depMins = <int>[];
      var valid = true;

      for (final r in rows) {
        if (!rawStops.containsKey(r.stopId)) {
          valid = false;
          break;
        }
        stopIds.add(r.stopId);
        arrMins.add(r.arrMin);
        depMins.add(r.depMin);
      }
      if (!valid) continue;

      final freqs = frequencies[tripId];
      if (freqs == null || freqs.isEmpty) {
        addTripToPattern(meta, tripId, stopIds, arrMins, depMins);
      } else {
        // Espande i record di frequencies.txt in corse concrete (utile per Metro).
        final baseStart = depMins.first;
        for (var fIdx = 0; fIdx < freqs.length; fIdx++) {
          final freq = freqs[fIdx];
          if (freq.headwaySecs <= 0) continue;
          var curSec = freq.startSec;
          var seq = 0;
          while (curSec <= freq.endSec) {
            final curMin = curSec ~/ 60;
            final delta = curMin - baseStart;
            addTripToPattern(
              meta,
              '$tripId#f$fIdx#$seq',
              stopIds,
              [for (final a in arrMins) a + delta],
              [for (final d in depMins) d + delta],
            );
            curSec += freq.headwaySecs;
            seq++;
          }
        }
      }
    }

    // Assegna indici compatti alle fermate usate.
    final sortedStopIds = usedStopIds.toList()..sort();
    final stopIndexById = <String, int>{};
    final stops = <TimetableStop>[];
    for (var i = 0; i < sortedStopIds.length; i++) {
      final sid = sortedStopIds[i];
      final s = rawStops[sid]!;
      stopIndexById[sid] = i;
      stops.add(
        TimetableStop(
          index: i,
          id: s.id,
          code: s.code,
          name: s.name,
          lat: s.position.lat,
          lon: s.position.lon,
          isMetro: metroStopIds.contains(sid),
        ),
      );
    }

    final patterns = <TimetablePattern>[];
    for (final group in patternGroups.values) {
      group.trips.sort(
        (a, b) => a.departureMinutes.first.compareTo(b.departureMinutes.first),
      );
      patterns.add(
        TimetablePattern(
          patternId: group.patternId,
          routeId: group.line.routeId,
          shortName: group.line.shortName,
          longName: group.line.longName,
          color: group.line.color,
          routeType: group.line.routeType,
          directionId: group.directionId,
          headsign: group.headsign,
          stopIndices: [for (final sid in group.stopIds) stopIndexById[sid]!],
          trips: group.trips,
        ),
      );
    }

    final footpaths = _buildFootpaths(stops);

    return TimetableBundle(
      feedVersion: feedVersion,
      generatedAt: generatedAt ?? DateTime.now(),
      stops: stops,
      patterns: patterns,
      footpaths: footpaths,
    );
  }

  List<List<Footpath>> _buildFootpaths(List<TimetableStop> stops) {
    final cellSize = maxFootpathMeters;
    final grid = <(int, int), List<int>>{};
    final pts = [for (final s in stops) s.position.meters];

    for (var i = 0; i < stops.length; i++) {
      final cx = (pts[i].x / cellSize).floor();
      final cy = (pts[i].y / cellSize).floor();
      (grid[(cx, cy)] ??= []).add(i);
    }

    final footpaths = List.generate(stops.length, (_) => <Footpath>[]);
    for (var i = 0; i < stops.length; i++) {
      final a = stops[i];
      final pa = pts[i];
      final cx = (pa.x / cellSize).floor();
      final cy = (pa.y / cellSize).floor();

      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          final bucket = grid[(cx + dx, cy + dy)];
          if (bucket == null) continue;
          for (final j in bucket) {
            if (j == i) continue;
            final d = pa.distanceTo(pts[j]);
            if (d > maxFootpathMeters) continue;
            final b = stops[j];
            var secs = (d / walkSpeedMetersPerSec).round().clamp(30, 1800);
            if (a.isMetro || b.isMetro) {
              secs += metroAccessPenaltySeconds;
            }
            footpaths[i].add(
              Footpath(toStopIndex: j, walkSeconds: secs, distanceMeters: d),
            );
          }
        }
      }
      footpaths[i].sort((x, y) => x.walkSeconds.compareTo(y.walkSeconds));
    }
    return footpaths;
  }

  Stream<List<String>> _rows(
    Directory dir,
    String fileName,
    void Function(Map<String, int>) onHeader, {
    bool Function(String firstField)? keepFirstField,
  }) async* {
    final file = File('${dir.path}/$fileName');
    if (!file.existsSync()) return;
    var isHeader = true;
    final stream = file
        .openRead()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    await for (final line in stream) {
      if (line.isEmpty) continue;
      if (isHeader) {
        onHeader(Csv.header(line));
        isHeader = false;
        continue;
      }
      if (keepFirstField != null) {
        final f = Csv.firstField(line);
        if (f == null || !keepFirstField(f)) continue;
      }
      yield Csv.split(line);
    }
  }

  Future<String?> _readFeedVersion(Directory dir) async {
    var cols = <String, int>{};
    await for (final row
        in _rows(dir, 'feed_info.txt', (c) => cols = c)) {
      return Csv.field(row, cols, 'feed_version');
    }
    return null;
  }

  Future<Map<String, TransitLine>> _readRoutes(Directory dir) async {
    var cols = <String, int>{};
    final out = <String, TransitLine>{};
    await for (final row in _rows(dir, 'routes.txt', (c) => cols = c)) {
      final id = Csv.field(row, cols, 'route_id');
      final short = Csv.field(row, cols, 'route_short_name');
      if (id == null || short == null) continue;
      out[id] = TransitLine(
        routeId: id,
        shortName: short,
        longName: Csv.field(row, cols, 'route_long_name'),
        color: Csv.field(row, cols, 'route_color'),
        routeType: int.tryParse(Csv.field(row, cols, 'route_type') ?? ''),
        sortOrder:
            int.tryParse(Csv.field(row, cols, 'route_sort_order') ?? ''),
      );
    }
    return out;
  }

  Future<Map<String, TransitStop>> _readStops(Directory dir) async {
    var cols = <String, int>{};
    final out = <String, TransitStop>{};
    await for (final row in _rows(dir, 'stops.txt', (c) => cols = c)) {
      final id = Csv.field(row, cols, 'stop_id');
      final name = Csv.field(row, cols, 'stop_name');
      final lat = double.tryParse(Csv.field(row, cols, 'stop_lat') ?? '');
      final lon = double.tryParse(Csv.field(row, cols, 'stop_lon') ?? '');
      if (id == null || name == null || lat == null || lon == null) continue;
      final pos = GeoPoint(lat, lon);
      if (!pos.isPlausible) continue;
      out[id] = TransitStop(
        id: id,
        code: Csv.field(row, cols, 'stop_code'),
        name: name,
        position: pos,
      );
    }
    return out;
  }

  Future<Map<String, int>> _readServiceMasks(Directory dir) async {
    final masks = <String, int>{};
    var cols = <String, int>{};
    await for (final row in _rows(dir, 'calendar.txt', (c) => cols = c)) {
      final sid = Csv.field(row, cols, 'service_id');
      if (sid == null) continue;
      var mask = 0;
      const weekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday'];
      if (weekdays.any((d) => Csv.field(row, cols, d) == '1')) {
        mask |= ServiceDayMask.weekday;
      }
      if (Csv.field(row, cols, 'saturday') == '1') {
        mask |= ServiceDayMask.saturday;
      }
      if (Csv.field(row, cols, 'sunday') == '1') {
        mask |= ServiceDayMask.sunday;
      }
      if (mask != 0) masks[sid] = mask;
    }

    // Integra service_id definiti solo in calendar_dates.txt (exception_type=1).
    var dateCols = <String, int>{};
    await for (final row
        in _rows(dir, 'calendar_dates.txt', (c) => dateCols = c)) {
      final sid = Csv.field(row, dateCols, 'service_id');
      final rawDate = Csv.field(row, dateCols, 'date');
      final excType = Csv.field(row, dateCols, 'exception_type');
      if (sid == null || rawDate == null || excType != '1') continue;
      if (rawDate.length != 8) continue;
      final y = int.tryParse(rawDate.substring(0, 4));
      final m = int.tryParse(rawDate.substring(4, 6));
      final d = int.tryParse(rawDate.substring(6, 8));
      if (y == null || m == null || d == null) continue;
      masks[sid] = (masks[sid] ?? 0) | ServiceDayMask.forDate(DateTime(y, m, d));
    }

    return masks;
  }

  Future<Map<String, _TripMeta>> _readTrips(
    Directory dir,
    Map<String, TransitLine> routes,
  ) async {
    var cols = <String, int>{};
    final out = <String, _TripMeta>{};
    await for (final row in _rows(
      dir,
      'trips.txt',
      (c) => cols = c,
      keepFirstField: routes.containsKey,
    )) {
      final routeId = Csv.field(row, cols, 'route_id');
      final serviceId = Csv.field(row, cols, 'service_id');
      final tripId = Csv.field(row, cols, 'trip_id');
      if (routeId == null ||
          serviceId == null ||
          tripId == null ||
          !routes.containsKey(routeId)) {
        continue;
      }
      out[tripId] = _TripMeta(
        routeId: routeId,
        serviceId: serviceId,
        directionId:
            int.tryParse(Csv.field(row, cols, 'direction_id') ?? '') ?? 0,
        headsign: Csv.field(row, cols, 'trip_headsign') ?? '',
      );
    }
    return out;
  }

  Future<Map<String, List<_FreqEntry>>> _readFrequencies(Directory dir) async {
    var cols = <String, int>{};
    final out = <String, List<_FreqEntry>>{};
    await for (final row in _rows(dir, 'frequencies.txt', (c) => cols = c)) {
      final tripId = Csv.field(row, cols, 'trip_id');
      final startSec = _parseGtfsSeconds(Csv.field(row, cols, 'start_time'));
      final endSec = _parseGtfsSeconds(Csv.field(row, cols, 'end_time'));
      final headway =
          int.tryParse(Csv.field(row, cols, 'headway_secs') ?? '');
      if (tripId == null ||
          startSec == null ||
          endSec == null ||
          headway == null) {
        continue;
      }
      (out[tripId] ??= []).add(
        _FreqEntry(startSec: startSec, endSec: endSec, headwaySecs: headway),
      );
    }
    return out;
  }

  Future<Map<String, List<_StopTimeRow>>> _readStopTimes(
    Directory dir,
    Set<String> validTripIds,
  ) async {
    var cols = <String, int>{};
    final out = <String, List<_StopTimeRow>>{};
    await for (final row in _rows(
      dir,
      'stop_times.txt',
      (c) => cols = c,
      keepFirstField: validTripIds.contains,
    )) {
      final tripId = Csv.field(row, cols, 'trip_id');
      if (tripId == null || !validTripIds.contains(tripId)) continue;
      final stopId = Csv.field(row, cols, 'stop_id');
      final seq = int.tryParse(Csv.field(row, cols, 'stop_sequence') ?? '');
      final arrSec = _parseGtfsSeconds(Csv.field(row, cols, 'arrival_time'));
      final depSec = _parseGtfsSeconds(Csv.field(row, cols, 'departure_time'));
      if (stopId == null || seq == null) continue;
      final aMin = (arrSec ?? depSec);
      final dMin = (depSec ?? arrSec);
      if (aMin == null || dMin == null) continue;
      (out[tripId] ??= []).add(
        _StopTimeRow(
          stopId: stopId,
          seq: seq,
          arrMin: aMin ~/ 60,
          depMin: dMin ~/ 60,
        ),
      );
    }
    return out;
  }

  static int? _parseGtfsSeconds(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final s = parts.length >= 3 ? (int.tryParse(parts[2]) ?? 0) : 0;
    if (h == null || m == null) return null;
    return h * 3600 + m * 60 + s;
  }
}

class _TripMeta {
  const _TripMeta({
    required this.routeId,
    required this.serviceId,
    required this.directionId,
    required this.headsign,
  });

  final String routeId;
  final String serviceId;
  final int directionId;
  final String headsign;
}

class _FreqEntry {
  const _FreqEntry({
    required this.startSec,
    required this.endSec,
    required this.headwaySecs,
  });

  final int startSec;
  final int endSec;
  final int headwaySecs;
}

class _StopTimeRow {
  const _StopTimeRow({
    required this.stopId,
    required this.seq,
    required this.arrMin,
    required this.depMin,
  });

  final String stopId;
  final int seq;
  final int arrMin;
  final int depMin;
}

class _PatternBuilder {
  _PatternBuilder({
    required this.patternId,
    required this.line,
    required this.directionId,
    required this.headsign,
    required this.stopIds,
  });

  final String patternId;
  final TransitLine line;
  final int directionId;
  final String headsign;
  final List<String> stopIds;
  final List<TimetableTrip> trips = [];
}
