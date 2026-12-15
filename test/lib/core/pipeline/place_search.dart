import 'dart:convert';

import '../config.dart';
import '../geo/projection.dart';
import '../models/transit.dart';
import '../net/gtt_http.dart';
import '../text/display_names.dart';
import 'stop_search.dart';

/// Tipo di luogo restituito dalla ricerca unificata.
enum PlaceKind { stop, address, poi, savedPlace }

/// Risultato di ricerca per una destinazione (fermata GTT, indirizzo/POI o luogo salvato).
class SearchPlace {
  const SearchPlace({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.position,
    required this.kind,
    this.stop,
    this.passaggi = const [],
  });

  final String id;
  final String title;
  final String subtitle;
  final GeoPoint position;
  final PlaceKind kind;
  final TransitStop? stop;
  final List<({String routeId, int directionId})> passaggi;
}

/// Ricerca unificata fra fermate locali (`IndiceFermate`) e indirizzi/POI
/// nell'area metropolitana di Torino tramite Photon OSM.
class PlaceSearchService {
  PlaceSearchService({GttHttp? http}) : _http = http ?? GttHttp();

  final GttHttp _http;
  final Map<String, List<SearchPlace>> _photonCache = {};

  static const _defaultCenter = GeoPoint(45.0703, 7.6869);

  /// Cerca [query] unendo fermate locali e geocoding Photon OSM.
  ///
  /// Se offline o Photon risponde errore, degrada alle sole fermate locali
  /// senza sollevare eccezioni.
  Future<List<SearchPlace>> search(
    String query, {
    IndiceFermate? fermate,
    GeoPoint? bias,
    int maxResults = 12,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final localStops = _searchStops(trimmed, fermate);
    if (trimmed.length < 2) {
      return localStops.take(maxResults).toList(growable: false);
    }

    final remotePlaces = await _searchPhoton(trimmed, bias: bias);
    final effectiveRemote = remotePlaces.isNotEmpty
        ? remotePlaces
        : await _searchNominatim(trimmed);

    final out = <SearchPlace>[];
    final seenIds = <String>{};

    // Bilancia fermate locali esatte e luoghi/indirizzi senza saturare la lista.
    for (final s in localStops.take(4)) {
      if (seenIds.add(s.id)) out.add(s);
    }
    for (final p in effectiveRemote.take(6)) {
      if (out.length >= maxResults) break;
      if (seenIds.add(p.id)) out.add(p);
    }
    for (final s in localStops.skip(4)) {
      if (out.length >= maxResults) break;
      if (seenIds.add(s.id)) out.add(s);
    }
    return out.take(maxResults).toList(growable: false);
  }

  List<SearchPlace> _searchStops(String query, IndiceFermate? fermate) {
    if (fermate == null) return const [];
    final matches = StopSearch.filter(fermate, query, max: 6);
    return [
      for (final f in matches)
        SearchPlace(
          id: 'stop:${f.stop.id}',
          title: DisplayNames.stop(f.stop),
          subtitle: f.stop.code != null
              ? 'Fermata ${f.stop.code}'
              : 'Fermata GTT',
          position: f.stop.position,
          kind: PlaceKind.stop,
          stop: f.stop,
          passaggi: f.passaggi,
        ),
    ];
  }

  Future<List<SearchPlace>> _searchPhoton(
    String query, {
    GeoPoint? bias,
  }) async {
    final normKey =
        '${query.toLowerCase()}|${bias?.lat.toStringAsFixed(2) ?? ""}|${bias?.lon.toStringAsFixed(2) ?? ""}';
    final cached = _photonCache[normKey];
    if (cached != null) return cached;

    final center = bias ?? _defaultCenter;
    // ATTENZIONE: NON passare lang=it — Photon supporta solo default/de/en/fr e risponde 400.
    final uri = Uri.parse(GttConfig.photonUrl).replace(
      queryParameters: {
        'q': query,
        'lat': center.lat.toString(),
        'lon': center.lon.toString(),
        'bbox':
            '${GttConfig.bboxMinLon},${GttConfig.bboxMinLat},${GttConfig.bboxMaxLon},${GttConfig.bboxMaxLat}',
        'limit': '8',
      },
    );

    final String body;
    try {
      body = await _http.getTextPolite(
        uri.toString(),
        timeout: const Duration(seconds: 8),
      );
    } on Object {
      return const [];
    }

    final Map<String, dynamic> json;
    try {
      json = jsonDecode(body) as Map<String, dynamic>;
    } on Object {
      return const [];
    }

    final features = (json['features'] as List?) ?? const [];
    final out = <SearchPlace>[];
    for (final raw in features) {
      if (raw is! Map<String, dynamic>) continue;
      final coords = (raw['geometry'] as Map<String, dynamic>?)?['coordinates'];
      if (coords is! List || coords.length < 2) continue;
      final lon = (coords[0] as num).toDouble();
      final lat = (coords[1] as num).toDouble();
      final point = GeoPoint(lat, lon);
      if (!point.isPlausible) continue;

      final props = (raw['properties'] as Map<String, dynamic>?) ?? const {};
      final name = (props['name'] as String?)?.trim();
      final street = (props['street'] as String?)?.trim();
      final house = (props['housenumber'] as String?)?.trim();
      final city = (props['city'] as String?)?.trim() ??
          (props['town'] as String?)?.trim() ??
          (props['village'] as String?)?.trim();
      final osmType = (props['osm_value'] as String?)?.trim();

      String title;
      if (name != null && name.isNotEmpty) {
        title = name;
      } else if (street != null && street.isNotEmpty) {
        title = house != null && house.isNotEmpty ? '$street $house' : street;
      } else {
        continue;
      }

      final subtitleParts = <String>[
        if (street != null &&
            street.isNotEmpty &&
            street.toLowerCase() != title.toLowerCase())
          house != null && house.isNotEmpty ? '$street $house' : street,
        if (city != null && city.isNotEmpty) city else 'Torino',
      ];

      final isAddress = osmType == 'house' ||
          osmType == 'residential' ||
          osmType == 'road' ||
          (name == null && street != null);

      final osmId = props['osm_id']?.toString() ??
          '${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}';

      out.add(
        SearchPlace(
          id: 'osm:$osmId',
          title: title,
          subtitle: subtitleParts.join(' · '),
          position: point,
          kind: isAddress ? PlaceKind.address : PlaceKind.poi,
        ),
      );
    }

    _photonCache[normKey] = out;
    return out;
  }

  Future<List<SearchPlace>> _searchNominatim(String query) async {
    final normKey = 'nom:${query.toLowerCase()}';
    final cached = _photonCache[normKey];
    if (cached != null) return cached;

    final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
      'format': 'jsonv2',
      'addressdetails': '1',
      'limit': '6',
      'bounded': '1',
      'viewbox':
          '${GttConfig.bboxMinLon},${GttConfig.bboxMaxLat},${GttConfig.bboxMaxLon},${GttConfig.bboxMinLat}',
      'q': query,
    });

    final String body;
    try {
      body = await _http.getTextPolite(
        uri.toString(),
        timeout: const Duration(seconds: 7),
      );
    } on Object {
      return const [];
    }

    final List<dynamic> list;
    try {
      final decoded = jsonDecode(body);
      if (decoded is! List) return const [];
      list = decoded;
    } on Object {
      return const [];
    }

    final out = <SearchPlace>[];
    for (final raw in list) {
      if (raw is! Map<String, dynamic>) continue;
      final lat = double.tryParse(raw['lat']?.toString() ?? '');
      final lon = double.tryParse(raw['lon']?.toString() ?? '');
      if (lat == null || lon == null) continue;
      final point = GeoPoint(lat, lon);
      if (!point.isPlausible) continue;

      final addr = (raw['address'] as Map<String, dynamic>?) ?? const {};
      final name = (raw['name'] as String?)?.trim();
      final road = (addr['road'] as String?)?.trim();
      final house = (addr['house_number'] as String?)?.trim();
      final city = (addr['city'] as String?)?.trim() ??
          (addr['town'] as String?)?.trim() ??
          (addr['village'] as String?)?.trim() ??
          'Torino';

      final String title;
      if (name != null && name.isNotEmpty) {
        title = name;
      } else if (road != null && road.isNotEmpty) {
        title = house != null && house.isNotEmpty ? '$road $house' : road;
      } else {
        final disp = (raw['display_name'] as String?)?.split(',').first.trim();
        if (disp == null || disp.isEmpty) continue;
        title = disp;
      }

      final subtitleParts = <String>[
        if (road != null &&
            road.isNotEmpty &&
            road.toLowerCase() != title.toLowerCase())
          house != null && house.isNotEmpty ? '$road $house' : road,
        city,
      ];

      final osmType = (raw['type'] as String?) ?? '';
      final isAddress =
          osmType == 'house' || osmType == 'residential' || road != null && name == null;
      final placeId = raw['place_id']?.toString() ??
          '${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}';

      out.add(
        SearchPlace(
          id: 'nom:$placeId',
          title: title,
          subtitle: subtitleParts.join(' · '),
          position: point,
          kind: isAddress ? PlaceKind.address : PlaceKind.poi,
        ),
      );
    }

    _photonCache[normKey] = out;
    return out;
  }

  void clearCache() => _photonCache.clear();
}
