import 'dart:async';

import 'package:flutter/material.dart';

import 'core/geo/projection.dart';
import 'core/models/transit.dart';
import 'core/text/display_names.dart';
import 'data/app_repository.dart';
import 'data/home_widget_bridge.dart';
import 'data/settings.dart';
import 'ui/favorite_stop_widget.dart';
import 'ui/home_screen.dart';
import 'ui/stop_screen.dart';
import 'ui/theme.dart';
import 'ui/watch_banner.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Limita la cache immagini per evitare accumulo di RAM sulle tile mappa.
  PaintingBinding.instance.imageCache.maximumSize = 80;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 40 << 20;
  final settings = await Settings.load();
  final repo = AppRepository(settings);
  // L'avvio non blocca la prima schermata: il GTFS pesa 24 MB e l'utente
  // deve vedere l'avanzamento, non una pagina bianca.
  unawaited(repo.initialise());
  runApp(GttApp(repo: repo));
}

class GttApp extends StatefulWidget {
  const GttApp({required this.repo, super.key});

  final AppRepository repo;

  @override
  State<GttApp> createState() => _GttAppState();
}

class _GttAppState extends State<GttApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  // Tornando all'app si riscaricano i dati, se sono di qualche minuto fa:
  // cosi' «Aggiorna» serve solo quando qualcosa non e' andato.
  late final AppLifecycleListener _ciclo;

  @override
  void initState() {
    super.initState();
    _ciclo = AppLifecycleListener(
      onPause: widget.repo.pauseBackgroundWork,
      onHide: widget.repo.pauseBackgroundWork,
      onResume: () {
        widget.repo.resumeBackgroundWork();
        widget.repo.aggiornaSeServe();
      },
    );
    HomeWidgetBridge.listenDeepLinks(_handleDeepLink);
    widget.repo.guidance.onOpenRequested = () {
      _navigatorKey.currentState?.popUntil((r) => r.isFirst);
      widget.repo.guidance.expand();
    };
  }

  void _handleDeepLink(Uri uri) {
    if (uri.scheme != 'deviato') return;
    if (uri.host == 'guidance') {
      _navigatorKey.currentState?.popUntil((r) => r.isFirst);
      widget.repo.guidance.expand();
      return;
    }
    if (uri.host == 'home') {
      _navigatorKey.currentState?.popUntil((r) => r.isFirst);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final navCtx = _navigatorKey.currentContext;
        if (navCtx == null || !mounted) return;
        showFavoriteStopPicker(
          navCtx,
          widget.repo,
          onSelected: (stop) async {
            await FavoriteWidgetStop.save(
              id: stop.id,
              name: DisplayNames.stop(stop),
              code: stop.code,
            );
          },
        );
      });
      return;
    }
    if (uri.host == 'stop') {
      final code = uri.queryParameters['code'];
      final id = uri.queryParameters['id'] ?? code ?? '';
      final name = uri.queryParameters['name'] ??
          (code != null && code.isNotEmpty ? 'Fermata $code' : 'Fermata');
      if (id.isEmpty && (code == null || code.isEmpty)) return;
      final stop = widget.repo.index?.stops[id] ??
          TransitStop(
            id: id,
            code: code,
            name: name,
            position: const GeoPoint(45.0703, 7.6869),
          );
      _navigatorKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => StopScreen(stop: stop, repo: widget.repo),
        ),
      );
    }
  }

  @override
  void dispose() {
    _ciclo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'DeviaTo',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      // La striscia dell'osservazione sta QUI e non nelle schermate:
      // deve comparire sopra tutte, comprese quelle che ancora non
      // esistono, e nessuna di loro deve saperne niente.
      builder: (context, child) =>
          WatchBanner(repo: repo, child: child ?? const SizedBox.shrink()),
      home: HomeScreen(repo: repo),
    );
  }
}
