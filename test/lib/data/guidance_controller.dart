import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/geo/projection.dart';
import '../core/pipeline/trip_planner.dart';

/// Ponte nativo per la notifica persistente/interattiva della Guida Attiva (iOS).
class GuidanceNotificationBridge {
  const GuidanceNotificationBridge._();

  static const channelName = 'it.caccapuzz.deviato/guidance_notification';
  static const _channel = MethodChannel(channelName);

  static Future<void> update({
    required String title,
    required String body,
    required String stepLabel,
    required bool hasNext,
  }) async {
    try {
      await _channel.invokeMethod<void>('updateGuidanceNotification', {
        'title': title,
        'body': body,
        'stepLabel': stepLabel,
        'hasNext': hasNext,
      });
    } on MissingPluginException {
      // Test o piattaforma non supportata.
    } on PlatformException {
      // Ignora errori transitori del bridge notifiche.
    }
  }

  static Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancelGuidanceNotification');
    } on MissingPluginException {
      // Test o piattaforma non supportata.
    } on PlatformException {
      // Ignora errori transitori del bridge notifiche.
    }
  }

  static void listenActions(void Function(String action) onAction) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onNotificationAction') {
        final action = call.arguments as String?;
        if (action != null && action.isNotEmpty) {
          onAction(action);
        }
      }
    });
  }
}

/// Controller persistente della Guida Attiva.
///
/// Rimane acceso anche quando l'utente naviga liberamente nell'app finché
/// non viene premuto esplicitamente [stop] ("Termina").
class ActiveGuidanceController extends ChangeNotifier {
  ActiveGuidanceController() {
    GuidanceNotificationBridge.listenActions(_handleNotificationAction);
  }

  TripOption? _option;
  List<TripOption> _allOptions = const [];
  int _selectedIndex = 0;
  GeoPoint? _origin;
  GeoPoint? _destination;
  String? _destinationTitle;
  int _currentLegIndex = 0;
  bool _isExpanded = true;
  VoidCallback? onOpenRequested;

  bool get isActive => _option != null;
  TripOption? get option => _option;
  List<TripOption> get allOptions => _allOptions;
  int get selectedIndex => _selectedIndex;
  GeoPoint? get origin => _origin;
  GeoPoint? get destination => _destination;
  String get destinationTitle => _destinationTitle ?? 'Destinazione';
  int get currentLegIndex => _currentLegIndex;
  bool get isExpanded => _isExpanded;

  List<TripLeg> get legs => _option?.legs ?? const [];

  TripLeg? get currentLeg {
    final l = legs;
    if (l.isEmpty) return null;
    return l[_currentLegIndex.clamp(0, l.length - 1)];
  }

  bool get canGoPrevious => isActive && _currentLegIndex > 0;
  bool get canGoNext => isActive && _currentLegIndex < legs.length - 1;

  void start({
    required TripOption option,
    required List<TripOption> allOptions,
    required int selectedIndex,
    required GeoPoint origin,
    required GeoPoint destination,
    required String destinationTitle,
    int initialLegIndex = 0,
  }) {
    _option = option;
    _allOptions = allOptions;
    _selectedIndex = selectedIndex;
    _origin = origin;
    _destination = destination;
    _destinationTitle = destinationTitle;
    _currentLegIndex = option.legs.isEmpty
        ? 0
        : initialLegIndex.clamp(0, option.legs.length - 1);
    _isExpanded = true;
    notifyListeners();
    unawaited(_syncNotification());
  }

  void nextLeg() {
    if (!canGoNext) return;
    _currentLegIndex++;
    notifyListeners();
    unawaited(_syncNotification());
  }

  void previousLeg() {
    if (!canGoPrevious) return;
    _currentLegIndex--;
    notifyListeners();
    unawaited(_syncNotification());
  }

  void goToLeg(int index) {
    if (!isActive || legs.isEmpty) return;
    final clamped = index.clamp(0, legs.length - 1);
    if (clamped == _currentLegIndex) return;
    _currentLegIndex = clamped;
    notifyListeners();
    unawaited(_syncNotification());
  }

  void expand() {
    if (!isActive || _isExpanded) return;
    _isExpanded = true;
    notifyListeners();
  }

  void collapse() {
    if (!isActive || !_isExpanded) return;
    _isExpanded = false;
    notifyListeners();
  }

  /// Unico modo per spegnere la guida attiva.
  void stop() {
    if (!isActive) return;
    _option = null;
    _allOptions = const [];
    _selectedIndex = 0;
    _origin = null;
    _destination = null;
    _destinationTitle = null;
    _currentLegIndex = 0;
    _isExpanded = true;
    notifyListeners();
    unawaited(GuidanceNotificationBridge.cancel());
  }

  void _handleNotificationAction(String action) {
    switch (action) {
      case 'next':
        nextLeg();
      case 'prev':
        previousLeg();
      case 'stop':
        stop();
      case 'open':
        expand();
        onOpenRequested?.call();
    }
  }

  Future<void> _syncNotification() async {
    final leg = currentLeg;
    final opt = _option;
    if (leg == null || opt == null) return;

    final stepNum = _currentLegIndex + 1;
    final totalSteps = opt.legs.length;
    final stepLabel = 'Tappa $stepNum/$totalSteps';

    final String title;
    final String body;
    if (leg.type == TripLegType.walk) {
      final destName = leg.toStop?.name ?? destinationTitle;
      final mins = (leg.duration.inSeconds / 60).ceil().clamp(1, 90);
      title = '$stepLabel · A piedi ($mins min)';
      body = 'Raggiungi $destName';
    } else {
      final lineName = leg.line?.shortName ?? '?';
      final dir = leg.headsign != null && leg.headsign!.isNotEmpty
          ? ' verso ${leg.headsign}'
          : '';
      final stopCode = leg.fromStop?.code != null && leg.fromStop!.code!.isNotEmpty
          ? ' (Fermata ${leg.fromStop!.code})'
          : '';
      final fromName = leg.fromStop?.name ?? 'fermata';
      final toName = leg.toStop?.name ?? destinationTitle;
      final dep = leg.departureTimeLabel != null
          ? ' · ${leg.departureTimeLabel}'
          : '';
      title = '$stepLabel · Linea $lineName$dir$dep';
      body = 'Sali a $fromName$stopCode → Scendi a $toName';
    }

    await GuidanceNotificationBridge.update(
      title: title,
      body: body,
      stepLabel: stepLabel,
      hasNext: canGoNext,
    );
  }
}
