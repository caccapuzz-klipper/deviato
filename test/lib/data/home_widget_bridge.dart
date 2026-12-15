import 'dart:convert';

import 'package:flutter/services.dart';

import '../core/sources/trip_updates_gtt.dart';

/// Ponte verso il Widget iOS nativo (WidgetKit via App Group) e gestione deep link.
///
/// Tutte le chiamate degradano silenziosamente su piattaforme senza implementazione
/// nativa (Android, Web, test unitari) intercettando [MissingPluginException].
class HomeWidgetBridge {
  const HomeWidgetBridge._();

  static const channelName = 'it.caccapuzz.deviato/widget';
  static const _channel = MethodChannel(channelName);

  /// Sincronizza la fermata preferita e gli ultimi arrivi con la WidgetKit Extension.
  static Future<void> syncFavoriteStop({
    required String id,
    required String name,
    String? code,
    List<String> lines = const [],
    ArriviFermata? arrivi,
  }) async {
    final now = DateTime.now();
    final arrivalsPayload = <Map<String, dynamic>>[];

    if (arrivi != null) {
      for (final linea in arrivi.linee.take(4)) {
        final next = linea.prossimoPassaggio;
        if (next == null) continue;
        arrivalsPayload.add({
          'line': linea.linea,
          'direction': linea.direzioneBreve ?? linea.direzione,
          'eta': next.etichettaTempo(now),
          'orario': next.orario,
          'isRealtime': next.isRealtime,
        });
      }
    }

    final payload = <String, dynamic>{
      'id': id,
      'name': name,
      if (code != null && code.isNotEmpty) 'code': code,
      'lines': lines,
      'updatedAt': now.toIso8601String(),
      'arrivals': arrivalsPayload,
    };

    try {
      await _channel.invokeMethod<void>('syncFavoriteStop', {
        'json': jsonEncode(payload),
      });
    } on MissingPluginException {
      // Piattaforma non supportata o ambiente di test.
    } on PlatformException {
      // Ignora errori transitori del bridge nativo.
    }
  }

  /// Rimuove i dati della fermata dal Widget iOS.
  static Future<void> clearFavoriteStop() async {
    try {
      await _channel.invokeMethod<void>('clearFavoriteStop');
    } on MissingPluginException {
      // Piattaforma non supportata o ambiente di test.
    } on PlatformException {
      // Ignora errori transitori del bridge nativo.
    }
  }

  /// Ascolta i deep link `deviato://...` dal runtime nativo e recupera l'eventuale link iniziale.
  static void listenDeepLinks(void Function(Uri uri) onUri) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onDeepLink') {
        final raw = call.arguments as String?;
        final uri = raw != null ? Uri.tryParse(raw) : null;
        if (uri != null) onUri(uri);
      }
    });

    _checkInitialLink(onUri);
  }

  static Future<void> _checkInitialLink(void Function(Uri uri) onUri) async {
    try {
      final raw = await _channel.invokeMethod<String>('getInitialLink');
      final uri = raw != null ? Uri.tryParse(raw) : null;
      if (uri != null) onUri(uri);
    } on MissingPluginException {
      // Piattaforma non supportata o ambiente di test.
    } on PlatformException {
      // Ignora errori transitori del bridge nativo.
    }
  }
}
