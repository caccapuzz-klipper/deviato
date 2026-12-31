import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../geo/projection.dart';
import '../models/transit.dart';

/// Maschera di servizio settimanale per le corse GTFS.
class ServiceDayMask {
  const ServiceDayMask._();

  static const int weekday = 1 << 0; // Lun-Ven
  static const int saturday = 1 << 1; // Sabato
  static const int sunday = 1 << 2; // Domenica/Festivi
  static const int all = weekday | saturday | sunday;

  static int forDate(DateTime date) => switch (date.weekday) {
        DateTime.saturday => saturday,
        DateTime.sunday => sunday,
        _ => weekday,
      };
}

/// Fermata compatta indicizzata numericamente per l'algoritmo RAPTOR.
class TimetableStop {
  const TimetableStop({
    required this.index,
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    this.code,
    this.isMetro = false,
  });

  final int index;
  final String id;
  final String? code;
  final String name;
  final double lat;
  final double lon;
  final bool isMetro;

  GeoPoint get position => GeoPoint(lat, lon);

  TransitStop toTransitStop() => TransitStop(
        id: id,
        code: code,
        name: name,
        position: position,
      );

  List<Object?> toCompactJson() => [
        id,
        code ?? '',
        name,
        double.parse(lat.toStringAsFixed(6)),
        double.parse(lon.toStringAsFixed(6)),
        if (isMetro) 1 else 0,
      ];

  factory TimetableStop.fromCompactJson(int index, List<dynamic> raw) =>
      TimetableStop(
        index: index,
        id: raw[0] as String,
        code: (raw[1] as String).isEmpty ? null : raw[1] as String,
        name: raw[2] as String,
        lat: (raw[3] as num).toDouble(),
        lon: (raw[4] as num).toDouble(),
        isMetro: raw.length > 5 && raw[5] == 1,
      );
}

/// Singola corsa di un pattern, con orari di partenza e arrivo per ciascuna
/// fermata espressi in minuti dalla mezzanotte (es. 24:30 = 1470).
class TimetableTrip {
  TimetableTrip({
    required this.tripId,
    required this.serviceMask,
    required List<int> departureMinutes,
    required List<int> arrivalMinutes,
    this.dayBitmask,
  })  : departureMinutes = Uint16List.fromList(departureMinutes),
        arrivalMinutes = Uint16List.fromList(arrivalMinutes);

  final String tripId;
  final int serviceMask;
  final Uint16List departureMinutes;
  final Uint16List arrivalMinutes;

  /// Bitmask esatta a 14 bit per i 14 giorni a partire da
  /// [TimetableBundle.calendarStartDate] (bit i = giorno +i).
  /// `null` nei bundle legacy: in quel caso si usa [serviceMask].
  final int? dayBitmask;

  bool runsOnMask(int mask) => (serviceMask & mask) != 0;

  bool runsOnDate(DateTime date, DateTime? calendarStart) {
    final bits = dayBitmask;
    if (bits != null && calendarStart != null) {
      final d = DateTime(date.year, date.month, date.day);
      final start =
          DateTime(calendarStart.year, calendarStart.month, calendarStart.day);
      final offset = d.difference(start).inDays;
      if (offset >= 0 && offset < 14) {
        return (bits & (1 << offset)) != 0;
      }
    }
    return runsOnMask(ServiceDayMask.forDate(date));
  }

  List<Object?> toCompactJson() {
    // Delta encoding rispetto alla partenza iniziale per compattare il JSON gzip.
    final baseDep = departureMinutes.isNotEmpty ? departureMinutes[0] : 0;
    final arrDeltas = <int>[];
    final depDeltas = <int>[];
    var prevArr = baseDep;
    var prevDep = baseDep;
    for (var i = 0; i < departureMinutes.length; i++) {
      final a = arrivalMinutes[i];
      final d = departureMinutes[i];
      arrDeltas.add(a - prevArr);
      depDeltas.add(d - prevDep);
      prevArr = a;
      prevDep = d;
    }
    return [
      tripId,
      serviceMask,
      baseDep,
      arrDeltas,
      depDeltas,
      if (dayBitmask != null) dayBitmask,
    ];
  }

  factory TimetableTrip.fromCompactJson(List<dynamic> raw) {
    final tripId = raw[0] as String;
    final mask = raw[1] as int;
    final baseDep = raw[2] as int;
    final arrDeltas = (raw[3] as List).cast<int>();
    final depDeltas = (raw[4] as List).cast<int>();
    final dayBits = raw.length > 5 ? (raw[5] as num?)?.toInt() : null;
    final arr = List<int>.filled(arrDeltas.length, 0);
    final dep = List<int>.filled(depDeltas.length, 0);
    var prevA = baseDep;
    var prevD = baseDep;
    for (var i = 0; i < depDeltas.length; i++) {
      prevA += arrDeltas[i];
      prevD += depDeltas[i];
      arr[i] = prevA;
      dep[i] = prevD;
    }
    return TimetableTrip(
      tripId: tripId,
      serviceMask: mask,
      departureMinutes: dep,
      arrivalMinutes: arr,
      dayBitmask: dayBits,
    );
  }
}

/// Pattern di corse che condividono linea, direzione e sequenza ordinata di fermate.
class TimetablePattern {
  TimetablePattern({
    required this.patternId,
    required this.routeId,
    required this.shortName,
    required this.directionId,
    required this.headsign,
    required List<int> stopIndices,
    required this.trips,
    this.longName,
    this.color,
    this.routeType,
  }) : stopIndices = Int32List.fromList(stopIndices);

  final String patternId;
  final String routeId;
  final String shortName;
  final String? longName;
  final String? color;
  final int? routeType;
  final int directionId;
  final String headsign;
  final Int32List stopIndices;
  final List<TimetableTrip> trips;

  bool get isMetro => routeType == 1;
  bool get isTram => routeType == 0;

  TransitLine toTransitLine() => TransitLine(
        routeId: routeId,
        shortName: shortName,
        longName: longName,
        color: color,
        routeType: routeType,
      );

  Map<String, Object?> toCompactJson() => {
        'id': patternId,
        'r': routeId,
        'sn': shortName,
        if (longName != null) 'ln': longName,
        if (color != null) 'c': color,
        if (routeType != null) 'rt': routeType,
        'd': directionId,
        'h': headsign,
        's': stopIndices.toList(growable: false),
        't': [for (final t in trips) t.toCompactJson()],
      };

  factory TimetablePattern.fromCompactJson(Map<String, dynamic> j) =>
      TimetablePattern(
        patternId: j['id'] as String,
        routeId: j['r'] as String,
        shortName: j['sn'] as String,
        longName: j['ln'] as String?,
        color: j['c'] as String?,
        routeType: j['rt'] as int?,
        directionId: j['d'] as int,
        headsign: j['h'] as String? ?? '',
        stopIndices: (j['s'] as List).cast<int>(),
        trips: [
          for (final t in (j['t'] as List).cast<List<dynamic>>())
            TimetableTrip.fromCompactJson(t),
        ],
      );
}

/// Collegamento pedonale precalcolato tra due fermate vicine (<= 400 m).
class Footpath {
  const Footpath({
    required this.toStopIndex,
    required this.walkSeconds,
    required this.distanceMeters,
  });

  final int toStopIndex;
  final int walkSeconds;
  final double distanceMeters;

  List<int> toCompactJson() => [
        toStopIndex,
        walkSeconds,
        distanceMeters.round(),
      ];

  factory Footpath.fromCompactJson(List<dynamic> raw) => Footpath(
        toStopIndex: raw[0] as int,
        walkSeconds: raw[1] as int,
        distanceMeters: (raw[2] as num).toDouble(),
      );
}

/// Pacchetto orario completo della rete GTT per il motore RAPTOR.
class TimetableBundle {
  TimetableBundle({
    required this.feedVersion,
    required this.generatedAt,
    required this.stops,
    required this.patterns,
    required this.footpaths,
    this.calendarStartDate,
  })  : stopIndexById = {for (final s in stops) s.id: s.index},
        patternsByStop = _buildPatternsByStop(stops.length, patterns);

  final String? feedVersion;
  final DateTime generatedAt;
  final DateTime? calendarStartDate;
  final List<TimetableStop> stops;
  final List<TimetablePattern> patterns;
  final List<List<Footpath>> footpaths;

  final Map<String, int> stopIndexById;
  final List<List<({int patternIdx, int stopPos})>> patternsByStop;

  static List<List<({int patternIdx, int stopPos})>> _buildPatternsByStop(
    int stopCount,
    List<TimetablePattern> patterns,
  ) {
    final out = List.generate(
      stopCount,
      (_) => <({int patternIdx, int stopPos})>[],
    );
    for (var pIdx = 0; pIdx < patterns.length; pIdx++) {
      final stopIndices = patterns[pIdx].stopIndices;
      for (var pos = 0; pos < stopIndices.length; pos++) {
        final sIdx = stopIndices[pos];
        if (sIdx >= 0 && sIdx < stopCount) {
          out[sIdx].add((patternIdx: pIdx, stopPos: pos));
        }
      }
    }
    return out;
  }

  Map<String, Object?> toJson() => {
        'v': 1,
        'feed': feedVersion,
        'gen': generatedAt.toUtc().toIso8601String(),
        if (calendarStartDate != null)
          'calStart': _formatYmd(calendarStartDate!),
        'stops': [for (final s in stops) s.toCompactJson()],
        'patterns': [for (final p in patterns) p.toCompactJson()],
        'footpaths': [
          for (final list in footpaths)
            [for (final f in list) f.toCompactJson()],
        ],
      };

  static String _formatYmd(DateTime d) =>
      '${d.year.toString().padLeft(4, "0")}-'
      '${d.month.toString().padLeft(2, "0")}-'
      '${d.day.toString().padLeft(2, "0")}';

  static DateTime? _parseYmd(String? raw) {
    if (raw == null) return null;
    final parts = raw.trim().split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  factory TimetableBundle.fromJson(Map<String, dynamic> j) {
    final rawStops = (j['stops'] as List).cast<List<dynamic>>();
    final stops = [
      for (var i = 0; i < rawStops.length; i++)
        TimetableStop.fromCompactJson(i, rawStops[i]),
    ];
    final patterns = [
      for (final p in (j['patterns'] as List).cast<Map<String, dynamic>>())
        TimetablePattern.fromCompactJson(p),
    ];
    final rawFootpaths = (j['footpaths'] as List).cast<List<dynamic>>();
    final footpaths = [
      for (final list in rawFootpaths)
        [
          for (final f in list.cast<List<dynamic>>())
            Footpath.fromCompactJson(f),
        ],
    ];
    return TimetableBundle(
      feedVersion: j['feed'] as String?,
      generatedAt:
          DateTime.tryParse(j['gen'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      calendarStartDate: _parseYmd(j['calStart'] as String?),
      stops: stops,
      patterns: patterns,
      footpaths: footpaths,
    );
  }

  List<int> toGzipBytes() {
    final jsonBytes = utf8.encode(jsonEncode(toJson()));
    return const GZipEncoder().encode(jsonBytes);
  }

  static TimetableBundle fromGzipBytes(List<int> bytes) {
    final decompressed = const GZipDecoder().decodeBytes(bytes);
    final map = jsonDecode(utf8.decode(decompressed)) as Map<String, dynamic>;
    return TimetableBundle.fromJson(map);
  }
}

/// Sintesi compatta dello stato deviazioni di una linea sull'intera rete.
class RouteDeviationSummary {
  const RouteDeviationSummary({
    required this.routeId,
    required this.hasActiveDeviation,
    this.suspendedStopIds = const {},
    this.skippedStopIds = const {},
    this.shortReason,
  });

  final String routeId;
  final bool hasActiveDeviation;
  final Set<String> suspendedStopIds;
  final Set<String> skippedStopIds;
  final String? shortReason;

  bool isStopBlocked(String stopId) =>
      suspendedStopIds.contains(stopId) || skippedStopIds.contains(stopId);

  Map<String, Object?> toJson() => {
        'r': routeId,
        'dev': hasActiveDeviation,
        if (suspendedStopIds.isNotEmpty) 'sosp': suspendedStopIds.toList(),
        if (skippedStopIds.isNotEmpty) 'salt': skippedStopIds.toList(),
        if (shortReason != null) 'motivo': shortReason,
      };

  factory RouteDeviationSummary.fromJson(Map<String, dynamic> j) =>
      RouteDeviationSummary(
        routeId: j['r'] as String,
        hasActiveDeviation: j['dev'] as bool? ?? false,
        suspendedStopIds:
            ((j['sosp'] as List?)?.cast<String>() ?? const []).toSet(),
        skippedStopIds:
            ((j['salt'] as List?)?.cast<String>() ?? const []).toSet(),
        shortReason: j['motivo'] as String?,
      );
}

/// Stato deviazioni e fermate bloccate per tutte le linee GTT (`deviazioni_attive.json`).
class NetworkDeviationsSummary {
  const NetworkDeviationsSummary({
    required this.feedVersion,
    required this.generatedAt,
    required this.byRoute,
  });

  final String? feedVersion;
  final DateTime generatedAt;
  final Map<String, RouteDeviationSummary> byRoute;

  bool hasDeviation(String routeId) =>
      byRoute[routeId]?.hasActiveDeviation ?? false;

  bool isStopBlocked(String routeId, String stopId) =>
      byRoute[routeId]?.isStopBlocked(stopId) ?? false;

  Map<String, Object?> toJson() => {
        'v': 1,
        'feed': feedVersion,
        'gen': generatedAt.toUtc().toIso8601String(),
        'linee': {
          for (final e in byRoute.entries) e.key: e.value.toJson(),
        },
      };

  factory NetworkDeviationsSummary.fromJson(Map<String, dynamic> j) {
    final raw = (j['linee'] as Map<String, dynamic>?) ?? const {};
    return NetworkDeviationsSummary(
      feedVersion: j['feed'] as String?,
      generatedAt:
          DateTime.tryParse(j['gen'] as String? ?? '')?.toLocal() ?? DateTime.now(),
      byRoute: {
        for (final e in raw.entries)
          if (e.value is Map<String, dynamic>)
            e.key: RouteDeviationSummary.fromJson(
              e.value as Map<String, dynamic>,
            ),
      },
    );
  }
}
