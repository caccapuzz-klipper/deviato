import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/geo/projection.dart';
import '../core/models/saved_journey.dart';
import '../core/models/saved_stop.dart';

/// Luogo salvato dall'utente (es. Casa, Lavoro, università) per calcolo rapido.
class SavedPlace {
  const SavedPlace({
    required this.id,
    required this.label,
    required this.address,
    required this.lat,
    required this.lon,
    this.iconName = 'place',
  });

  final String id;
  final String label;
  final String address;
  final double lat;
  final double lon;
  final String iconName;

  GeoPoint get position => GeoPoint(lat, lon);

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'address': address,
        'lat': lat,
        'lon': lon,
        'iconName': iconName,
      };

  static SavedPlace? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] as String?;
    final label = raw['label'] as String?;
    final address = raw['address'] as String?;
    final lat = (raw['lat'] as num?)?.toDouble();
    final lon = (raw['lon'] as num?)?.toDouble();
    if (id == null || label == null || lat == null || lon == null) return null;
    return SavedPlace(
      id: id,
      label: label,
      address: address ?? label,
      lat: lat,
      lon: lon,
      iconName: (raw['iconName'] as String?) ?? 'place',
    );
  }
}

/// Le poche cose che l'app deve ricordare: le linee e le fermate di chi la
/// usa.
///
/// Niente chiavi: gli avvisi li legge il job su GitHub, per tutti. Una
/// chiave salvata dalle versioni precedenti resta nelle preferenze, ma non
/// la legge piu' nessuno.
class Settings {
  Settings(this._prefs);

  static const _kWatchlist = 'watchlist';
  static const _kSavedStops = 'fermate_salvate';
  static const _kSavedJourneys = 'pagine_salvate_percorsi';
  static const _kStopsHintSeen = 'suggerimento_fermate_visto';
  static const _kSavedPlaces = 'luoghi_salvati';
  static const _kRecentSearches = 'ricerche_recenti';

  final SharedPreferences _prefs;

  static Future<Settings> load() async {
    final prefs = await SharedPreferences.getInstance();
    // Quello che le versioni precedenti salvavano e che ora non serve piu':
    // la chiave del modello — non deve restare sul telefono se nessuno la
    // usa — e gli esiti calcolati in locale, sostituiti dai file del job.
    for (final k in _vecchie) {
      if (prefs.containsKey(k)) await prefs.remove(k);
    }
    return Settings(prefs);
  }

  static const _vecchie = ['openrouter_key', 'llm_model', 'esiti_controlli_v1'];

  /// Le linee che interessano, coi nomi che usa la gente ("55", "STAR 1").
  /// Poche: il sistema lavora per linea, non sulla rete intera.
  List<String> get watchlist => _prefs.getStringList(_kWatchlist) ?? const [];

  Future<void> setWatchlist(List<String> lines) =>
      _prefs.setStringList(_kWatchlist, lines);

  Future<void> addLine(String line) async {
    final l = line.trim();
    if (l.isEmpty) return;
    final current = watchlist.toList();
    if (current.any((x) => x.toUpperCase() == l.toUpperCase())) return;
    current.add(l);
    await setWatchlist(current);
  }

  Future<void> removeLine(String line) async {
    await setWatchlist(
        watchlist.where((x) => x != line).toList(growable: false));
  }

  /// Le fermate che l'utente usa, nell'ordine in cui le ha salvate.
  ///
  /// Una voce illeggibile si salta invece di far fallire tutte le altre:
  /// meglio perdere una fermata che tutte.
  List<SavedStop> get savedStops => [
        for (final raw in _prefs.getStringList(_kSavedStops) ?? const [])
          ?_decode(raw),
      ];

  Future<void> setSavedStops(List<SavedStop> stops) => _prefs.setStringList(
      _kSavedStops, [for (final s in stops) jsonEncode(s.toJson())]);

  Future<void> addSavedStop(SavedStop stop) async {
    final current = savedStops;
    if (current.any(stop.same)) return;
    await setSavedStops([...current, stop]);
  }

  Future<void> removeSavedStop(SavedStop stop) =>
      setSavedStops(savedStops.where((s) => !s.same(stop)).toList());

  static SavedStop? _decode(String raw) {
    try {
      return SavedStop.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  /// Il suggerimento su come salvare una fermata e' gia' stato chiuso.
  bool get stopsHintSeen => _prefs.getBool(_kStopsHintSeen) ?? false;

  Future<void> setStopsHintSeen() => _prefs.setBool(_kStopsHintSeen, true);

  /// Pagine di salvataggio percorsi con cambi multipli.
  List<SavedJourneyPage> get savedJourneys => [
        for (final raw in _prefs.getStringList(_kSavedJourneys) ?? const [])
          ?_decodeJourney(raw),
      ];

  Future<void> setSavedJourneys(List<SavedJourneyPage> journeys) =>
      _prefs.setStringList(
        _kSavedJourneys,
        [for (final j in journeys) jsonEncode(j.toJson())],
      );

  Future<void> saveJourney(SavedJourneyPage journey) async {
    final current = savedJourneys;
    final index = current.indexWhere((j) => j.id == journey.id);
    if (index >= 0) {
      final updated = current.toList();
      updated[index] = journey;
      await setSavedJourneys(updated);
    } else {
      await setSavedJourneys([...current, journey]);
    }
  }

  Future<void> removeSavedJourney(String id) =>
      setSavedJourneys(savedJourneys.where((j) => j.id != id).toList());

  static SavedJourneyPage? _decodeJourney(String raw) {
    try {
      return SavedJourneyPage.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  /// Luoghi rapidi salvati (Casa, Lavoro, preferiti).
  List<SavedPlace> get savedPlaces => [
        for (final raw in _prefs.getStringList(_kSavedPlaces) ?? const [])
          ?_decodePlace(raw),
      ];

  Future<void> setSavedPlaces(List<SavedPlace> places) => _prefs.setStringList(
        _kSavedPlaces,
        [for (final p in places) jsonEncode(p.toJson())],
      );

  Future<void> savePlace(SavedPlace place) async {
    final current = savedPlaces.toList();
    final idx = current.indexWhere((p) => p.id == place.id);
    if (idx >= 0) {
      current[idx] = place;
    } else {
      current.add(place);
    }
    await setSavedPlaces(current);
  }

  Future<void> removeSavedPlace(String id) =>
      setSavedPlaces(savedPlaces.where((p) => p.id != id).toList());

  static SavedPlace? _decodePlace(String raw) {
    try {
      return SavedPlace.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  /// Ricerche recenti (massimo 6 voci, dalla più recente).
  List<SavedPlace> get recentSearches => [
        for (final raw in _prefs.getStringList(_kRecentSearches) ?? const [])
          ?_decodePlace(raw),
      ];

  Future<void> addRecentSearch(SavedPlace place) async {
    final current = recentSearches.where((p) => p.id != place.id).toList();
    current.insert(0, place);
    final capped = current.take(6).toList(growable: false);
    await _prefs.setStringList(
      _kRecentSearches,
      [for (final p in capped) jsonEncode(p.toJson())],
    );
  }
}
