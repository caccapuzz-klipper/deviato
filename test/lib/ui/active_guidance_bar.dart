import 'dart:async';

import 'package:flutter/material.dart';

import '../core/geo/geometry.dart';
import '../core/geo/projection.dart';
import '../core/pipeline/trip_planner.dart';
import '../core/routing/transfer_verifier.dart';
import '../core/text/display_names.dart';
import '../data/app_repository.dart';
import '../data/user_location.dart';
import 'line_badge.dart';
import 'transit_theme.dart';
import 'trip_planner_sheet.dart';

/// Overlay persistente della Guida Attiva.
///
/// Rimane acceso finché l'utente non preme esplicitamente "Termina",
/// supporta navigazione libera nell'app tramite modalità compatta (`collapse`),
/// spostamento semplice `‹ Indietro` / `Avanti ›`, selezione diretta della tappa
/// e verifica coincidenze alla palina.
class ActiveGuidanceHost extends StatefulWidget {
  const ActiveGuidanceHost({
    required this.repo,
    this.onLocationUpdate,
    this.onReroute,
    super.key,
  });

  final AppRepository repo;
  final void Function(GeoPoint point)? onLocationUpdate;
  final VoidCallback? onReroute;

  @override
  State<ActiveGuidanceHost> createState() => _ActiveGuidanceHostState();
}

class _ActiveGuidanceHostState extends State<ActiveGuidanceHost> {
  final _userLocation = UserLocation();
  StreamSubscription<GeoPoint>? _sub;
  Timer? _transferTimer;
  int? _lastLegIndex;
  int? _remainingStops;
  double? _remainingWalkMeters;
  bool _needsReroute = false;
  bool _nextStopHapticSent = false;
  TransferConnectionCheck? _liveTransferCheck;

  @override
  void initState() {
    super.initState();
    _startTracking();
    _checkNextTransfer();
    _transferTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted &&
          widget.repo.isInBackground != true &&
          widget.repo.guidance.isActive) {
        _checkNextTransfer();
      }
    });
  }

  Future<void> _checkNextTransfer() async {
    final g = widget.repo.guidance;
    final opt = g.option;
    if (opt == null) return;
    final currentIdx = g.currentLegIndex;
    final check = await const TransferConnectionVerifier().verifyNextTransfer(
      option: opt,
      currentLegIndex: currentIdx,
      tripUpdates: widget.repo.tripUpdates,
    );
    if (!mounted || g.currentLegIndex != currentIdx) return;
    setState(() {
      _liveTransferCheck = check;
      if (check?.status == TransferStatus.missed) {
        _needsReroute = true;
      }
    });
  }

  Future<void> _startTracking() async {
    final denial = await _userLocation.ensurePermission();
    if (denial != null || !mounted) return;
    _sub = _userLocation.follow().listen((pos) {
      widget.onLocationUpdate?.call(pos);
      _updateProgress(pos);
    });
  }

  void _resetStepProgress() {
    _remainingStops = null;
    _remainingWalkMeters = null;
    _nextStopHapticSent = false;
    _needsReroute = false;
    _liveTransferCheck = null;
  }

  void _updateProgress(GeoPoint pos) {
    final g = widget.repo.guidance;
    final opt = g.option;
    if (opt == null) return;
    final legs = opt.legs;
    final idx = g.currentLegIndex.clamp(0, legs.length - 1);
    final leg = legs[idx];

    var rerouteNeeded = false;
    int? stopsLeft;
    double? walkLeft;

    if (leg.geometry.length >= 2) {
      final lineMeters = [for (final p in leg.geometry) p.meters];
      final proj = Geometry.projectOnPolyline(pos.meters, lineMeters);
      final totalLen = Geometry.length(lineMeters);

      if (leg.type == TripLegType.walk) {
        walkLeft = (totalLen - proj.alongMeters).clamp(0.0, totalLen);
        if (proj.distance > 150) {
          rerouteNeeded = true;
        }
      } else if (leg.intermediateStops.length >= 2) {
        var nearestIdx = 0;
        var bestDist = double.infinity;
        for (var i = 0; i < leg.intermediateStops.length; i++) {
          final d = leg.intermediateStops[i].position.meters
              .distanceTo(pos.meters);
          if (d < bestDist) {
            bestDist = d;
            nearestIdx = i;
          }
        }
        stopsLeft =
            (leg.intermediateStops.length - 1 - nearestIdx).clamp(0, 99);
        if (stopsLeft == 1 && !_nextStopHapticSent) {
          _nextStopHapticSent = true;
          TransitHaptics.medium();
        }
      }
    }

    if (idx + 1 < legs.length) {
      final nextLeg = legs[idx + 1];
      if (nextLeg.scheduledDeparture != null &&
          DateTime.now().isAfter(
            nextLeg.scheduledDeparture!.add(const Duration(minutes: 2)),
          )) {
        rerouteNeeded = true;
      }
    }

    // Avanza automaticamente alla tappa successiva entro 45 m dal target.
    final target = leg.toStop?.position ??
        (leg.geometry.isNotEmpty ? leg.geometry.last : null);
    if (g.canGoNext &&
        target != null &&
        pos.meters.distanceTo(target.meters) < 45) {
      TransitHaptics.medium();
      _resetStepProgress();
      g.nextLeg();
      unawaited(_checkNextTransfer());
      return;
    }

    if (mounted) {
      setState(() {
        _remainingStops = stopsLeft;
        _remainingWalkMeters = walkLeft;
        _needsReroute = rerouteNeeded ||
            (_liveTransferCheck?.status == TransferStatus.missed);
      });
    }
  }

  @override
  void dispose() {
    _transferTimer?.cancel();
    _sub?.cancel();
    _userLocation.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.repo.guidance,
      builder: (context, _) {
        final g = widget.repo.guidance;
        final opt = g.option;
        if (!g.isActive || opt == null || opt.legs.isEmpty) {
          return const SizedBox.shrink();
        }

        final idx = g.currentLegIndex.clamp(0, opt.legs.length - 1);
        if (_lastLegIndex != idx) {
          _lastLegIndex = idx;
          _resetStepProgress();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_checkNextTransfer());
          });
        }

        final leg = opt.legs[idx];
        final mins = (leg.duration.inSeconds / 60).ceil().clamp(1, 999);
        final destTitle = g.destinationTitle;
        final instruction = _buildInstruction(leg, destTitle);

        if (!g.isExpanded) {
          return _CollapsedGuidancePill(
            leg: leg,
            stepLabel: 'Tappa ${idx + 1}/${opt.legs.length}',
            instruction: instruction,
            canPrevious: g.canGoPrevious,
            canNext: g.canGoNext,
            onPrevious: () {
              TransitHaptics.selection();
              g.previousLeg();
            },
            onNext: () {
              TransitHaptics.selection();
              g.nextLeg();
            },
            onExpand: () {
              TransitHaptics.light();
              g.expand();
            },
          );
        }

        final headsign = leg.headsign;
        final stopCode = leg.fromStop?.code;
        final brandPrimary = TransitColors.brandPrimary(context);
        final onBrand = TransitColors.onBrandPrimary(context);

        return Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: TransitColors.cardBackground(context),
            borderRadius: BorderRadius.circular(TransitSizes.radiusCard),
            border: Border.all(
              color: _remainingStops == 1
                  ? TransitColors.statusWarning
                  : brandPrimary,
              width: 1.5,
            ),
            boxShadow: TransitSizes.elevationFab,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header: titolo attivo + riduci per navigare l'app + termina discreto
              Row(
                children: [
                  const TransitLiveWaveIcon(size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Guida attiva · Tappa ${idx + 1}/${opt.legs.length}',
                      style: TransitTypography.microBadge(
                        context,
                        color: brandPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    tooltip: 'Riduci e usa l\'app',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      TransitHaptics.light();
                      g.collapse();
                    },
                  ),
                  const SizedBox(width: 4),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: TransitColors.statusDanger,
                      side: const BorderSide(
                        color: TransitColors.statusDanger,
                        width: 0.9,
                      ),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: () {
                      TransitHaptics.medium();
                      g.stop();
                    },
                    child: const Text('Termina'),
                  ),
                ],
              ),
              const SizedBox(height: 6),

              // Pillole cliccabili delle tappe
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < opt.legs.length; i++) ...[
                      if (i > 0) const SizedBox(width: 6),
                      _StepChip(
                        index: i,
                        leg: opt.legs[i],
                        selected: i == idx,
                        onTap: () {
                          TransitHaptics.selection();
                          g.goToLeg(i);
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Istruzione tappa corrente + ETA
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (leg.line case final l?) ...[
                    LineBadge(line: l, height: 28),
                    const SizedBox(width: 10),
                  ] else
                    Padding(
                      padding: const EdgeInsets.only(right: 10, top: 2),
                      child: Icon(
                        Icons.directions_walk_rounded,
                        color: brandPrimary,
                      ),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AnimatedSwitcher(
                          duration: TransitMotion.duration(
                              context, TransitMotion.fast),
                          child: Text(
                            instruction,
                            key: ValueKey('$idx:$instruction'),
                            style: TransitTypography.stopName(context)
                                .copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (leg.type == TripLegType.transit &&
                            ((headsign != null && headsign.isNotEmpty) ||
                                (stopCode != null && stopCode.isNotEmpty)))
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              [
                                if (headsign != null && headsign.isNotEmpty)
                                  'verso $headsign',
                                if (stopCode != null && stopCode.isNotEmpty)
                                  'Palina $stopCode',
                              ].join(' · '),
                              style: TransitTypography.metadata(context),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TransitEtaPill(
                    minutes: '$mins',
                    unit: 'min',
                    isLive: leg.isRealtime,
                  ),
                ],
              ),

              if (_liveTransferCheck case final check?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TransferStatusBadge(check: check),
                ),

              TransitAnimatedExpand(
                expanded: _needsReroute && widget.onReroute != null,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: FilledButton.tonalIcon(
                    onPressed: widget.onReroute,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text(
                      'Percorso variato / coincidenza a rischio · Ricalcola',
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 10),
              // Navigazione semplice Indietro / Avanti
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: g.canGoPrevious
                          ? () {
                              TransitHaptics.selection();
                              g.previousLeg();
                            }
                          : null,
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                      label: const Text('Indietro'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: brandPrimary,
                        foregroundColor: onBrand,
                      ),
                      onPressed: g.canGoNext
                          ? () {
                              TransitHaptics.selection();
                              g.nextLeg();
                            }
                          : null,
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      label: Text(
                        g.canGoNext ? 'Avanti' : 'Ultima tappa',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  String _buildInstruction(TripLeg leg, String destTitle) {
    if (leg.type == TripLegType.walk) {
      final dist = (_remainingWalkMeters ?? leg.distanceMeters).round();
      return leg.toStop != null
          ? 'Cammina $dist m verso ${DisplayNames.stop(leg.toStop!)}'
          : 'Cammina $dist m verso $destTitle';
    }
    final board =
        leg.fromStop != null ? DisplayNames.stop(leg.fromStop!) : 'fermata';
    final alight =
        leg.toStop != null ? DisplayNames.stop(leg.toStop!) : 'destinazione';
    if (_remainingStops == 1) {
      return 'Scendi alla prossima fermata ($alight)!';
    }
    if (_remainingStops != null && _remainingStops! > 1) {
      return 'A bordo ${leg.line?.shortName ?? ""} · Scendi tra $_remainingStops fermate a $alight';
    }
    final dep =
        leg.departureTimeLabel != null ? ' (${leg.departureTimeLabel})' : '';
    return 'Prendi ${leg.line?.shortName ?? ""}$dep a $board → $alight';
  }
}

class _CollapsedGuidancePill extends StatelessWidget {
  const _CollapsedGuidancePill({
    required this.leg,
    required this.stepLabel,
    required this.instruction,
    required this.canPrevious,
    required this.canNext,
    required this.onPrevious,
    required this.onNext,
    required this.onExpand,
  });

  final TripLeg leg;
  final String stepLabel;
  final String instruction;
  final bool canPrevious;
  final bool canNext;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final brand = TransitColors.brandPrimary(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(
        color: TransitColors.cardBackground(context),
        borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
        border: Border.all(color: brand, width: 1.5),
        boxShadow: TransitSizes.elevationFab,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
        onTap: onExpand,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
          child: Row(
            children: [
              const TransitLiveWaveIcon(size: 14),
              const SizedBox(width: 8),
              if (leg.line case final l?) ...[
                LineBadge(line: l, height: 22),
                const SizedBox(width: 8),
              ] else ...[
                Icon(Icons.directions_walk_rounded, size: 17, color: brand),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      stepLabel,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: brand,
                      ),
                    ),
                    Text(
                      instruction,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TransitTypography.metadata(context).copyWith(
                        color: TransitColors.label(context),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_left_rounded, size: 20),
                tooltip: 'Tappa precedente',
                visualDensity: VisualDensity.compact,
                onPressed: canPrevious ? onPrevious : null,
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right_rounded, size: 20),
                tooltip: 'Tappa successiva',
                visualDensity: VisualDensity.compact,
                onPressed: canNext ? onNext : null,
              ),
              IconButton(
                icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 20),
                tooltip: 'Espandi guida',
                visualDensity: VisualDensity.compact,
                onPressed: onExpand,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StepChip extends StatelessWidget {
  const _StepChip({
    required this.index,
    required this.leg,
    required this.selected,
    required this.onTap,
  });

  final int index;
  final TripLeg leg;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = leg.type == TripLegType.walk
        ? '${index + 1}. A piedi'
        : '${index + 1}. ${leg.line?.shortName ?? "Mezzo"}';
    final brand = TransitColors.brandPrimary(context);
    final onBrand = TransitColors.onBrandPrimary(context);
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? onBrand : TransitColors.label(context),
        ),
      ),
      selected: selected,
      selectedColor: brand,
      backgroundColor: TransitColors.secondarySurface(context),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onSelected: (_) => onTap(),
    );
  }
}
