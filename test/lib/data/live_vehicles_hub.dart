import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/pipeline/vehicle_watch.dart';
import '../core/sources/vehicles_source.dart';

/// Hub centralizzato per le posizioni in tempo reale dei mezzi GTT.
///
/// Sostituisce i timer duplicati delle singole card: scarica e decodifica
/// il feed GTFS-Realtime una sola volta per ciclo, coalescando le richieste
/// concorrenti e mettendosi in pausa quando l'app va in background.
class LiveVehiclesHub extends ChangeNotifier {
  LiveVehiclesHub({
    VehiclesSource? source,
    this.pollInterval = const Duration(seconds: 20),
  }) : _source = source ?? VehiclesSource();

  final VehiclesSource _source;
  final Duration pollInterval;

  List<VehicleObservation> _allVehicles = const [];
  final Map<String, List<VehicleObservation>> _byRoute = {};
  final Map<String, List<VehicleTrack>> _tracksByRoute = {};

  int _totalInFeed = 0;
  bool _feedIsOff = false;
  DateTime? _lastUpdated;
  bool _isLoading = false;
  String? _lastError;
  bool _isStarted = false;
  bool _isPaused = false;
  bool _disposed = false;

  Timer? _timer;
  Future<void>? _inFlight;

  List<VehicleObservation> get allVehicles => _allVehicles;
  int get totalInFeed => _totalInFeed;
  bool get feedIsOff => _feedIsOff;
  DateTime? get lastUpdated => _lastUpdated;
  bool get isLoading => _isLoading;
  String? get lastError => _lastError;
  bool get isStarted => _isStarted;
  bool get isPaused => _isPaused;

  /// Tutte le osservazioni correnti per la linea [routeId] (con fallback su chiave normalizzata).
  List<VehicleObservation> vehiclesForRoute(String routeId) =>
      _byRoute[routeId] ??
      _byRoute[VehiclesSource.normalizeRouteKey(routeId)] ??
      const [];

  /// Tracce istantanee compatibili con i widget mappa per [routeId].
  List<VehicleTrack> tracksForRoute(String routeId) =>
      _tracksByRoute[routeId] ??
      _tracksByRoute[VehiclesSource.normalizeRouteKey(routeId)] ??
      const [];

  /// Avvia il polling periodico se non già avviato.
  void start() {
    if (_disposed || _isStarted) return;
    _isStarted = true;
    if (!_isPaused) {
      _scheduleTimer();
      unawaited(refreshNow());
    }
  }

  /// Ferma il polling periodico.
  void stop() {
    _isStarted = false;
    _timer?.cancel();
    _timer = null;
  }

  /// Sospende il timer mentre l'app è in background.
  void pause() {
    if (_isPaused) return;
    _isPaused = true;
    _timer?.cancel();
    _timer = null;
    if (!_disposed) notifyListeners();
  }

  /// Riprende il polling al rientro in primo piano, aggiornando se i dati sono vecchi.
  void resume() {
    if (!_isPaused || _disposed) return;
    _isPaused = false;
    if (_isStarted) {
      _scheduleTimer();
      final last = _lastUpdated;
      if (last == null || DateTime.now().difference(last) >= pollInterval) {
        unawaited(refreshNow());
      } else {
        notifyListeners();
      }
    }
  }

  void _scheduleTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(pollInterval, (_) {
      if (!_isPaused && !_disposed) {
        unawaited(refreshNow());
      }
    });
  }

  /// Aggiorna il feed coalescando eventuali chiamate concorrenti.
  Future<void> refreshNow() {
    if (_disposed) return Future.value();
    final existing = _inFlight;
    if (existing != null) return existing;

    final future = _performFetch();
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
  }

  Future<void> _performFetch() async {
    _isLoading = true;
    if (!_disposed) notifyListeners();

    try {
      final snapshot = await _source.fetch();
      if (_disposed) return;

      final grouped = <String, List<VehicleObservation>>{};
      final groupedTracks = <String, List<VehicleTrack>>{};

      for (final obs in snapshot.matching) {
        final track = VehicleTrack(obs.vehicleId)..points.add(obs);
        (grouped[obs.routeId] ??= []).add(obs);
        (groupedTracks[obs.routeId] ??= []).add(track);
        final norm = VehiclesSource.normalizeRouteKey(obs.routeId);
        if (norm != obs.routeId) {
          (grouped[norm] ??= []).add(obs);
          (groupedTracks[norm] ??= []).add(track);
        }
      }

      _allVehicles = List.unmodifiable(snapshot.matching);
      _byRoute
        ..clear()
        ..addAll({
          for (final e in grouped.entries) e.key: List.unmodifiable(e.value),
        });
      _tracksByRoute
        ..clear()
        ..addAll({
          for (final e in groupedTracks.entries)
            e.key: List.unmodifiable(e.value),
        });
      _totalInFeed = snapshot.totalInFeed;
      _feedIsOff = snapshot.feedIsOff;
      _lastUpdated = DateTime.now();
      _lastError = null;
    } on Object catch (e) {
      if (_disposed) return;
      _lastError = '$e';
    } finally {
      _isLoading = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}
