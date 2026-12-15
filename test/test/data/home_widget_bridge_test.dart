import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/sources/trip_updates_gtt.dart';
import 'package:gtt_deviazioni/data/home_widget_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(HomeWidgetBridge.channelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('non lancia eccezioni quando il plugin nativo manca', () async {
    await expectLater(
      HomeWidgetBridge.syncFavoriteStop(
        id: 'S40',
        name: 'Porta Nuova',
        code: '40',
      ),
      completes,
    );
    await expectLater(HomeWidgetBridge.clearFavoriteStop(), completes);
  });

  test('invia payload JSON su syncFavoriteStop e gestisce clear e deep link',
      () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'getInitialLink') {
        return 'deviato://stop?code=40&id=S40&name=Porta+Nuova';
      }
      return null;
    });

    final receivedUris = <Uri>[];
    HomeWidgetBridge.listenDeepLinks(receivedUris.add);
    await Future<void>.delayed(Duration.zero);

    expect(receivedUris, hasLength(1));
    expect(receivedUris.single.scheme, 'deviato');
    expect(receivedUris.single.host, 'stop');
    expect(receivedUris.single.queryParameters['code'], '40');

    await HomeWidgetBridge.syncFavoriteStop(
      id: 'S40',
      name: 'Porta Nuova',
      code: '40',
      lines: ['4', '15'],
      arrivi: ArriviFermata(
        stopCode: '40',
        stopId: 'S40',
        lettoIl: DateTime(2026, 12, 15, 11, 0),
        linee: const [
          ArriviLinea(
            linea: '4',
            direzione: 'FALCHERA',
            direzioneBreve: 'FALCHERA',
            passaggi: [PassaggioArrivo(orario: '11:05', isRealtime: true)],
          ),
        ],
      ),
    );

    final syncCall = calls.firstWhere((c) => c.method == 'syncFavoriteStop');
    final jsonStr = (syncCall.arguments as Map)['json'] as String;
    final decoded = jsonDecode(jsonStr) as Map<String, dynamic>;
    expect(decoded['id'], 'S40');
    expect(decoded['name'], 'Porta Nuova');
    expect(decoded['code'], '40');
    expect((decoded['arrivals'] as List).length, 1);

    await HomeWidgetBridge.clearFavoriteStop();
    expect(calls.any((c) => c.method == 'clearFavoriteStop'), isTrue);
  });
}
