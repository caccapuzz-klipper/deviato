import 'dart:async';

import 'package:flutter/material.dart';

import '../core/models/transit.dart';
import '../core/pipeline/trip_planner.dart';
import '../core/text/display_names.dart';
import '../data/app_repository.dart';
import '../data/guidance_controller.dart';
import 'line_screen.dart';
import 'transit_theme.dart';

/// La striscia che resta in cima mentre si guardano i mezzi.
///
/// L'osservazione continua mentre si fa altro nell'app, e prima di questa
/// striscia si vedeva **solo** sulla riga di quella linea nella home:
/// dal dettaglio di un'altra linea, o dalle impostazioni, non c'era modo
/// né di sapere che era accesa né di fermarla senza tornare indietro e
/// riaprire proprio quella linea.
///
/// È lo stesso motivo per cui iOS tiene una barra in cima durante una
/// chiamata: un'attività che prosegue mentre guardi altro deve restare
/// visibile e interrompibile da dove sei.
///
/// Vive nel `builder` di `MaterialApp`, quindi sta sopra ogni schermata
/// senza che nessuna di esse ne sappia niente.
class WatchBanner extends StatefulWidget {
  const WatchBanner({required this.repo, required this.child, super.key});

  final AppRepository repo;
  final Widget child;

  @override
  State<WatchBanner> createState() => _WatchBannerState();
}

class _WatchBannerState extends State<WatchBanner> {
  Timer? _tic;

  @override
  void initState() {
    super.initState();
    // Il tempo che manca scorre anche fra un campione e l'altro: senza
    // questo resterebbe fermo fino al prossimo aggiornamento, cioe' fino
    // a 20 secondi, e sembrerebbe bloccato.
    _tic = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && widget.repo.watchingRouteId != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tic?.cancel();
    super.dispose();
  }

  /// Porta alla linea osservata da qualunque punto dell'app.
  ///
  /// Si torna prima alla radice: altrimenti toccando la striscia mentre si
  /// e' gia' su quella linea se ne impilerebbe una seconda copia.
  void _apri() {
    final line = widget.repo.watchingLine;
    if (line == null) return;
    final nav = Navigator.of(context);
    nav.popUntil((r) => r.isFirst);
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => LineScreen(repo: widget.repo, line: line),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.repo, widget.repo.guidance]),
      builder: (context, _) {
        final repo = widget.repo;
        final line = repo.watchingLine;
        final guidance = repo.guidance;
        final showWatch =
            line != null && repo.visibleLineRouteId != line.routeId;
        final showGuidanceRibbon = guidance.isActive && !guidance.isExpanded;

        if (!showWatch && !showGuidanceRibbon) {
          return widget.child;
        }

        return Column(
          children: [
            if (showWatch)
              _Striscia(
                line: line,
                mezzi: repo.liveTracks.length,
                tempo: _tempo(repo),
                onTap: _apri,
                onStop: repo.stopWatch,
              ),
            if (showGuidanceRibbon)
              MediaQuery.removePadding(
                context: context,
                removeTop: showWatch,
                child: _GuidanceRibbon(
                  guidance: guidance,
                  onOpen: () {
                    Navigator.of(context).popUntil((r) => r.isFirst);
                    guidance.expand();
                  },
                ),
              ),
            // La striscia ha gia' consumato la barra di stato: senza
            // toglierla, ogni AppBar sotto la conta una seconda volta.
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: widget.child,
              ),
            ),
          ],
        );
      },
    );
  }

  /// "da 4 min": si guarda finche' non si interrompe, e quello che serve
  /// sapere e' da quanto.
  static String _tempo(AppRepository repo) {
    final d = repo.watchElapsed ?? Duration.zero;
    return d.inMinutes < 1 ? 'da meno di 1 min' : 'da ${d.inMinutes} min';
  }
}

class _GuidanceRibbon extends StatelessWidget {
  const _GuidanceRibbon({
    required this.guidance,
    required this.onOpen,
  });

  final ActiveGuidanceController guidance;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final leg = guidance.currentLeg;
    if (leg == null) return const SizedBox.shrink();
    final stepNum = guidance.currentLegIndex + 1;
    final total = guidance.legs.length;
    final label = leg.type == TripLegType.walk
        ? 'A piedi → ${leg.toStop != null ? DisplayNames.stop(leg.toStop!) : guidance.destinationTitle}'
        : 'Linea ${leg.line?.shortName ?? ""} → ${leg.toStop != null ? DisplayNames.stop(leg.toStop!) : guidance.destinationTitle}';
    final brand = TransitColors.brandPrimary(context);
    final onBrand = TransitColors.onBrandPrimary(context);

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
            onTap: onOpen,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
              decoration: BoxDecoration(
                color: brand,
                borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x33000000),
                    blurRadius: 8,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Icon(Icons.navigation_rounded, size: 16, color: onBrand),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '$stepNum/$total · $label',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onBrand,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.chevron_left_rounded,
                        size: 20, color: onBrand),
                    tooltip: 'Tappa precedente',
                    visualDensity: VisualDensity.compact,
                    onPressed:
                        guidance.canGoPrevious ? guidance.previousLeg : null,
                  ),
                  IconButton(
                    icon: Icon(Icons.chevron_right_rounded,
                        size: 20, color: onBrand),
                    tooltip: 'Tappa successiva',
                    visualDensity: VisualDensity.compact,
                    onPressed: guidance.canGoNext ? guidance.nextLeg : null,
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, size: 18, color: onBrand),
                    tooltip: 'Termina guida',
                    visualDensity: VisualDensity.compact,
                    onPressed: guidance.stop,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Striscia extends StatelessWidget {
  const _Striscia({
    required this.line,
    required this.mezzi,
    required this.tempo,
    required this.onTap,
    required this.onStop,
  });

  final TransitLine line;
  final int mezzi;
  final String tempo;
  final VoidCallback onTap;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Material(
          color: Colors.transparent,
          child: Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xEB010101) : const Color(0xF2102A43),
              borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.18),
                width: 0.8,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x3D000000),
                  blurRadius: 10,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                child: Row(
                  children: [
                    const TransitLiveWaveIcon(size: 15, color: TransitColors.greenVibrant),
                    const SizedBox(width: 8),
                    Icon(
                      line.isTram ? Icons.tram : Icons.directions_bus,
                      size: 18,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${line.shortName} · ${mezzi == 0 ? "in attesa di mezzi" : "$mezzi ${mezzi == 1 ? "mezzo" : "mezzi"}"} · $tempo',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Semantics(
                      button: true,
                      label: 'Interrompi',
                      child: IconButton(
                        icon: const Icon(Icons.stop_circle_outlined),
                        color: Colors.white70,
                        iconSize: 22,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                        onPressed: onStop,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
