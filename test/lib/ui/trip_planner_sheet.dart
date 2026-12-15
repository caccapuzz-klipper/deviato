import 'dart:async';

import 'package:flutter/material.dart';

import '../core/deviation_service.dart';
import '../core/geo/geometry.dart';
import '../core/geo/projection.dart';
import '../core/pipeline/stop_search.dart';
import '../core/pipeline/trip_planner.dart';
import '../core/pipeline/walking_router.dart';
import '../core/routing/raptor_router.dart';
import '../core/routing/transfer_verifier.dart';
import '../core/text/display_names.dart';
import '../data/app_repository.dart';
import '../data/user_location.dart';
import 'destination_search_sheet.dart';
import 'line_badge.dart';
import 'transit_theme.dart';

/// Risultato della pianificazione: opzione scelta, tutte le alternative per
/// la mappa e flag di avvio guida dal vivo.
class TripPlanOutcome {
  const TripPlanOutcome({
    required this.option,
    required this.allOptions,
    required this.selectedIndex,
    required this.origin,
    required this.destination,
    required this.destinationTitle,
    required this.startGuidance,
  });

  final TripOption option;
  final List<TripOption> allOptions;
  final int selectedIndex;
  final GeoPoint origin;
  final GeoPoint destination;
  final String destinationTitle;
  final bool startGuidance;

  TripPlanOutcome selectIndex(int index) {
    final safe = index.clamp(0, allOptions.length - 1);
    return TripPlanOutcome(
      option: allOptions[safe],
      allOptions: allOptions,
      selectedIndex: safe,
      origin: origin,
      destination: destination,
      destinationTitle: destinationTitle,
      startGuidance: startGuidance,
    );
  }
}

/// Mostra le soluzioni di viaggio ottimali (fino a 2 cambi / 3 mezzi) verso [destination].
Future<TripPlanOutcome?> showTripPlannerSheet(
  BuildContext context, {
  required AppRepository repo,
  required DestinationSelection destination,
  GeoPoint? initialOrigin,
}) {
  return showModalBottomSheet<TripPlanOutcome>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.88,
      child: _TripPlannerSheet(
        repo: repo,
        destination: destination,
        initialOrigin: initialOrigin,
      ),
    ),
  );
}

class _TripPlannerSheet extends StatefulWidget {
  const _TripPlannerSheet({
    required this.repo,
    required this.destination,
    this.initialOrigin,
  });

  final AppRepository repo;
  final DestinationSelection destination;
  final GeoPoint? initialOrigin;

  @override
  State<_TripPlannerSheet> createState() => _TripPlannerSheetState();
}

class _TripPlannerSheetState extends State<_TripPlannerSheet> {
  static const _torinoCenter = GeoPoint(45.0703, 7.6869);

  late GeoPoint _origin = widget.initialOrigin ?? _torinoCenter;
  late bool _usedFallbackOrigin = widget.initialOrigin == null;
  String? _customOriginTitle;
  bool _loading = true;
  String? _error;
  List<TripOption> _options = const [];
  int _selectedIdx = 0;

  QueryTimeMode _timeMode = QueryTimeMode.departNow;
  TimeOfDay? _customTime;
  bool _preferLessWalking = false;
  bool _avoidDeviations = false;

  @override
  void initState() {
    super.initState();
    unawaited(_compute());
  }

  DateTime _resolvedQueryTime() {
    final now = DateTime.now();
    if (_timeMode == QueryTimeMode.departNow || _customTime == null) {
      return now;
    }
    return DateTime(
      now.year,
      now.month,
      now.day,
      _customTime!.hour,
      _customTime!.minute,
    );
  }

  Future<void> _pickTimeMode() async {
    final choice = await showModalBottomSheet<QueryTimeMode>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const TransitSheetHandle(),
            ListTile(
              leading: const Icon(Icons.schedule_rounded),
              title: const Text('Parti adesso'),
              onTap: () => Navigator.pop(ctx, QueryTimeMode.departNow),
            ),
            ListTile(
              leading: const Icon(Icons.departure_board_rounded),
              title: const Text('Parti alle…'),
              onTap: () => Navigator.pop(ctx, QueryTimeMode.departAt),
            ),
            ListTile(
              leading: const Icon(Icons.flag_rounded),
              title: const Text('Arriva entro le…'),
              onTap: () => Navigator.pop(ctx, QueryTimeMode.arriveBy),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == QueryTimeMode.departNow) {
      setState(() {
        _timeMode = QueryTimeMode.departNow;
        _customTime = null;
      });
      unawaited(_compute());
      return;
    }
    final picked = await showTimePicker(
      context: context,
      initialTime: _customTime ?? TimeOfDay.now(),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _timeMode = choice;
      _customTime = picked;
    });
    unawaited(_compute());
  }

  Future<void> _compute() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    if (widget.initialOrigin == null && _customOriginTitle == null) {
      final loc = UserLocation();
      final denial = await loc.ensurePermission();
      if (denial == null) {
        final gps = await loc.current();
        if (gps != null && gps.isPlausible) {
          _origin = gps;
          _usedFallbackOrigin = false;
        }
      }
    }

    await Future.wait([
      widget.repo.caricaFermate(),
      widget.repo.caricaDatiRouting(),
    ]);
    final overlay = await widget.repo.realtimeOverlay.fetch();

    final indice = widget.repo.fermateRete;
    if (!mounted) return;
    if (indice == null && widget.repo.timetable == null) {
      setState(() {
        _loading = false;
        _error = widget.repo.erroreFermate ??
            'Dati fermate/orari non disponibili. Controlla la connessione e riprova.';
      });
      return;
    }

    final statuses = <String, LineStatus>{
      for (final s in widget.repo.statuses) s.line.routeId: s,
    };

    try {
      final opts = await const TripPlanner().plan(
        origin: _origin,
        destination: widget.destination.position,
        indice: indice ??
            const IndiceFermate(feed: null, fermate: [], capolinea: {}),
        allLines: widget.repo.allLines,
        statuses: statuses,
        tripUpdates: widget.repo.tripUpdates,
        walkingRouter: WalkingRouter(http: widget.repo.http),
        now: _resolvedQueryTime(),
        timetable: widget.repo.timetable,
        networkDeviations: widget.repo.networkDeviations,
        realtimeOverlay: overlay,
        timeMode: _timeMode,
        maxTransfers: 2,
        preferLessWalking: _preferLessWalking,
        avoidDeviations: _avoidDeviations,
        loadShape: widget.repo.loadShapeFor,
      );
      if (!mounted) return;
      setState(() {
        _options = opts;
        _selectedIdx = 0;
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Impossibile calcolare il percorso: $e';
      });
    }
  }

  void _finish(int index, {required bool startGuidance}) {
    if (_options.isEmpty) return;
    TransitHaptics.medium();
    final safe = index.clamp(0, _options.length - 1);
    Navigator.pop(
      context,
      TripPlanOutcome(
        option: _options[safe],
        allOptions: _options,
        selectedIndex: safe,
        origin: _origin,
        destination: widget.destination.position,
        destinationTitle: widget.destination.title,
        startGuidance: startGuidance,
      ),
    );
  }

  Future<void> _pickCustomOrigin() async {
    final chosen = await showDestinationSearchSheet(
      context,
      widget.repo,
      userLocation: _origin,
      title: 'Da dove parti?',
      hintText: 'Cerca partenza (indirizzo, luogo o fermata)',
    );
    if (chosen == null || !mounted) return;
    setState(() {
      _origin = chosen.position;
      _customOriginTitle = chosen.title;
      _usedFallbackOrigin = false;
    });
    unawaited(_compute());
  }

  String _timeLabel() {
    if (_timeMode == QueryTimeMode.departNow || _customTime == null) {
      return 'Parti adesso';
    }
    final hh = _customTime!.hour.toString().padLeft(2, '0');
    final mm = _customTime!.minute.toString().padLeft(2, '0');
    return _timeMode == QueryTimeMode.departAt
        ? 'Parti alle $hh:$mm'
        : 'Arriva entro $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const TransitSheetHandle(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Verso ${widget.destination.title}',
                      style: TransitTypography.directionTitle(context),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    InkWell(
                      onTap: _pickCustomOrigin,
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                _customOriginTitle != null
                                    ? 'Da: $_customOriginTitle'
                                    : (_usedFallbackOrigin
                                        ? 'Da: Centro Torino (tocca per cambiare)'
                                        : 'Da: La tua posizione (tocca per cambiare)'),
                                style: TransitTypography.metadata(context),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.edit_rounded,
                              size: 13,
                              color: TransitColors.brandPrimary(context),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Ricalcola percorso',
                onPressed: _loading ? null : _compute,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                TransitFilterPill(
                  icon: Icons.schedule_rounded,
                  label: '${_timeLabel()} ▾',
                  selected: _timeMode != QueryTimeMode.departNow,
                  onTap: _pickTimeMode,
                ),
                const SizedBox(width: 8),
                TransitFilterPill(
                  icon: Icons.directions_walk_rounded,
                  label: 'Meno a piedi',
                  selected: _preferLessWalking,
                  onTap: () {
                    setState(() => _preferLessWalking = !_preferLessWalking);
                    unawaited(_compute());
                  },
                ),
                const SizedBox(width: 8),
                TransitFilterPill(
                  icon: Icons.alt_route_rounded,
                  label: 'Evita deviazioni',
                  selected: _avoidDeviations,
                  onTap: () {
                    setState(() => _avoidDeviations = !_avoidDeviations);
                    unawaited(_compute());
                  },
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 12),
                      Text('Calcolo percorsi ottimali (fino a 2 cambi)…'),
                    ],
                  ),
                )
              : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: _compute,
                              child: const Text('Riprova'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : _options.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'Nessun percorso trovato entro 900 m a piedi dalle fermate GTT.',
                              textAlign: TextAlign.center,
                              style: TransitTypography.metadata(context),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                          itemCount: _options.length,
                          itemBuilder: (context, index) {
                            final opt = _options[index];
                            return _TripOptionCard(
                              option: opt,
                              selected: _selectedIdx == index,
                              onTap: () {
                                TransitHaptics.selection();
                                setState(() => _selectedIdx = index);
                              },
                              onPreviewMap: () =>
                                  _finish(index, startGuidance: false),
                              onStartGuidance: () =>
                                  _finish(index, startGuidance: true),
                            );
                          },
                        ),
        ),
      ],
    );
  }
}

class _TripOptionCard extends StatefulWidget {
  const _TripOptionCard({
    required this.option,
    required this.selected,
    required this.onTap,
    required this.onPreviewMap,
    required this.onStartGuidance,
  });

  final TripOption option;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onPreviewMap;
  final VoidCallback onStartGuidance;

  @override
  State<_TripOptionCard> createState() => _TripOptionCardState();
}

class _TripOptionCardState extends State<_TripOptionCard> {
  final Set<int> _expandedLegs = {};

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, "0")}:${t.minute.toString().padLeft(2, "0")}';

  @override
  Widget build(BuildContext context) {
    final option = widget.option;
    final mins = option.totalDuration.inMinutes.clamp(1, 999);
    final walkMins =
        (option.totalWalkMeters / WalkingRouter.walkingSpeedMetersPerSec / 60)
            .round();
    final firstTransit = option.transitLegs.firstOrNull;
    final hasLive = option.transitLegs.any((l) => l.isRealtime);
    final freq = option.primaryFrequencyMinutes;
    final timeRange =
        (option.departureTime != null && option.arrivalTime != null)
            ? '${_hhmm(option.departureTime!)} – ${_hhmm(option.arrivalTime!)}'
            : null;

    return AnimatedContainer(
      duration: TransitMotion.duration(context, TransitMotion.fast),
      curve: TransitMotion.smooth,
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: TransitColors.cardBackground(context),
        borderRadius: BorderRadius.circular(TransitSizes.radiusCard),
        border: Border.all(
          color: widget.selected
              ? TransitColors.brandPrimary(context)
              : TransitColors.separator(context),
          width: widget.selected ? 2 : TransitSizes.hairline,
        ),
        boxShadow: widget.selected
            ? TransitSizes.elevationFab
            : TransitSizes.elevationCard,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(TransitSizes.radiusCard),
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (timeRange != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Text(
                              timeRange,
                              style: TransitTypography.stopName(context)
                                  .copyWith(fontWeight: FontWeight.w800),
                            ),
                          ),
                        Wrap(
                          spacing: 5,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (option.isPureWalk)
                              const Chip(
                                avatar: Icon(Icons.directions_walk_rounded,
                                    size: 16),
                                label: Text('A piedi'),
                                visualDensity: VisualDensity.compact,
                              )
                            else
                              for (var i = 0;
                                  i < option.transitLegs.length;
                                  i++) ...[
                                if (i > 0)
                                  Icon(
                                    Icons.arrow_forward_ios_rounded,
                                    size: 11,
                                    color:
                                        TransitColors.secondaryLabel(context),
                                  ),
                                _GroupedBadges(leg: option.transitLegs[i]),
                              ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TransitEtaPill(
                    minutes: '$mins',
                    unit: 'min',
                    isLive: hasLive,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (firstTransit?.departureTimeLabel case final dep?)
                    Text(
                      '$dep da ${firstTransit!.fromStop != null ? DisplayNames.stop(firstTransit.fromStop!) : "fermata"}',
                      style: TransitTypography.metadata(context).copyWith(
                        color: firstTransit.isRealtime
                            ? TransitColors.brandGreen
                            : null,
                        fontWeight: firstTransit.isRealtime
                            ? FontWeight.w700
                            : FontWeight.w600,
                      ),
                    ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.directions_walk_rounded,
                        size: 13,
                        color: TransitColors.secondaryLabel(context),
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '$walkMins min',
                        style: TransitTypography.metadata(context),
                      ),
                    ],
                  ),
                  if (freq != null)
                    Text(
                      '· ogni $freq min',
                      style: TransitTypography.metadata(context),
                    ),
                  if (option.transitLegs.any((l) => l.isMetroStatic))
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x1AD32F2F),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'Metro: orario previsto',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFD32F2F),
                        ),
                      ),
                    ),
                ],
              ),
              if (option.hasSkippedStop)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 15,
                        color: TransitColors.statusDanger,
                      ),
                      const SizedBox(width: 5),
                      const Expanded(
                        child: Text(
                          'Fermata interessata da sospensione/deviazione',
                          style: TextStyle(
                            color: TransitColors.statusDanger,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else if (option.hasAnyDeviation)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        size: 15,
                        color: TransitColors.statusWarning,
                      ),
                      const SizedBox(width: 5),
                      const Expanded(
                        child: Text(
                          'Linea con deviazione attiva (fermate servite)',
                          style: TextStyle(
                            color: TransitColors.statusWarning,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              for (final leg in option.transitLegs)
                if (leg.transferCheck case final check?)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: _TransferStatusPill(check: check),
                  ),
              TransitAnimatedExpand(
                expanded: widget.selected,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Divider(height: 18),
                    for (var i = 0; i < option.legs.length; i++)
                      _LegRow(
                        leg: option.legs[i],
                        expanded: _expandedLegs.contains(i),
                        onToggleStops:
                            option.legs[i].intermediateStops.length > 2
                                ? () => setState(() {
                                      if (!_expandedLegs.add(i)) {
                                        _expandedLegs.remove(i);
                                      }
                                    })
                                : null,
                      ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: widget.onPreviewMap,
                            icon: const Icon(Icons.map_outlined, size: 17),
                            label: const Text('Vedi su mappa'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: TransitColors.brandPrimary(context),
                              foregroundColor: TransitColors.onBrandPrimary(context),
                            ),
                            onPressed: widget.onStartGuidance,
                            icon: const Icon(Icons.navigation_rounded, size: 17),
                            label: const Text('Avvia guida'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupedBadges extends StatelessWidget {
  const _GroupedBadges({required this.leg});

  final TripLeg leg;

  @override
  Widget build(BuildContext context) {
    final lines = leg.alternativeLines.isNotEmpty
        ? leg.alternativeLines
        : [if (leg.line != null) leg.line!];
    if (lines.isEmpty) return const SizedBox.shrink();
    if (lines.length == 1) {
      return LineBadge(line: lines.first, height: 24);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: BoxDecoration(
        color: TransitColors.secondarySurface(context),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < lines.length && i < 3; i++) ...[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(
                  '/',
                  style: TransitTypography.metadata(context),
                ),
              ),
            LineBadge(line: lines[i], height: 22),
          ],
        ],
      ),
    );
  }
}

class _LegRow extends StatelessWidget {
  const _LegRow({
    required this.leg,
    required this.expanded,
    this.onToggleStops,
  });

  final TripLeg leg;
  final bool expanded;
  final VoidCallback? onToggleStops;

  @override
  Widget build(BuildContext context) {
    final mins = (leg.duration.inSeconds / 60).ceil().clamp(1, 999);
    if (leg.type == TripLegType.walk) {
      final target = leg.toStop != null
          ? 'verso ${DisplayNames.stop(leg.toStop!)}'
          : 'fino a destinazione';
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            const Icon(Icons.directions_walk_rounded, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Cammina ${leg.distanceMeters.round()} m $target',
                style: TransitTypography.metadata(context)
                    .copyWith(color: TransitColors.label(context)),
              ),
            ),
            Text('$mins min', style: TransitTypography.metadata(context)),
          ],
        ),
      );
    }

    final fromName =
        leg.fromStop != null ? DisplayNames.stop(leg.fromStop!) : 'Salita';
    final toName =
        leg.toStop != null ? DisplayNames.stop(leg.toStop!) : 'Discesa';
    final stopsCount =
        leg.intermediateStops.isNotEmpty ? leg.intermediateStops.length - 1 : 0;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                leg.isMetroStatic
                    ? Icons.subway_rounded
                    : Icons.directions_bus_rounded,
                size: 16,
                color: leg.isMetroStatic
                    ? const Color(0xFFD32F2F)
                    : TransitColors.brandGreen,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Linea ${leg.line?.shortName ?? ""} · $fromName → $toName',
                      style: TransitTypography.metadata(context).copyWith(
                        color: TransitColors.label(context),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (stopsCount > 1)
                      GestureDetector(
                        onTap: onToggleStops,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            expanded
                                ? 'Nascondi $stopsCount fermate ▴'
                                : '$stopsCount fermate · tocca per dettagli ▾',
                            style: const TextStyle(
                              fontSize: 11,
                              color: TransitColors.brandGreen,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Text('$mins min', style: TransitTypography.metadata(context)),
            ],
          ),
          TransitAnimatedExpand(
            expanded: expanded && leg.intermediateStops.length > 2,
            child: Padding(
              padding: const EdgeInsets.only(left: 24, top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (leg.intermediateStops.length > 2)
                    for (final s in leg.intermediateStops.sublist(
                      1,
                      leg.intermediateStops.length - 1,
                    ))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1.5),
                        child: Text(
                          '• ${DisplayNames.stop(s)}',
                          style: TransitTypography.metadata(context),
                        ),
                      ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

typedef TransferStatusBadge = _TransferStatusPill;

class _TransferStatusPill extends StatelessWidget {
  const _TransferStatusPill({required this.check});

  final TransferConnectionCheck check;

  @override
  Widget build(BuildContext context) {
    final stopName = DisplayNames.stop(check.transferStop);
    final Color color;
    final IconData icon;
    final String text;

    switch (check.status) {
      case TransferStatus.comfortable:
        color = TransitColors.statusGood;
        icon = Icons.check_circle_outline_rounded;
        text =
            'Cambio a $stopName: ${check.lineName} alle ${check.departureLabel ?? "--"}'
            ' (${check.isRealtime ? "live · " : ""}+${check.marginMinutes ?? 0} min)';
      case TransferStatus.tight:
        color = TransitColors.statusWarning;
        icon = Icons.schedule_rounded;
        text =
            'Coincidenza stretta a $stopName: ${check.lineName} alle ${check.departureLabel ?? "--"}'
            ' (${check.marginMinutes ?? 0} min)';
      case TransferStatus.missed:
        color = TransitColors.statusDanger;
        icon = Icons.warning_amber_rounded;
        text = check.departureLabel != null
            ? 'Coincidenza spostata a $stopName · prossimo ${check.lineName} alle ${check.departureLabel}${check.isRealtime ? " (live)" : ""}'
            : 'Nessun passaggio imminente per ${check.lineName} a $stopName';
      case TransferStatus.scheduledOnly:
        color = const Color(0xFFD32F2F);
        icon = Icons.subway_rounded;
        text =
            'Cambio Metro a $stopName alle ${check.departureLabel ?? "--"} (orario previsto)';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Overlay avanzato per la guida dal vivo con conteggio fermate rimanenti,
/// verifica periodica delle coincidenze alla palina di cambio e animazioni fluide.
class LiveGuidanceOverlay extends StatefulWidget {
  const LiveGuidanceOverlay({
    required this.outcome,
    required this.onStop,
    this.repo,
    this.onLocationUpdate,
    this.onReroute,
    super.key,
  });

  final TripPlanOutcome outcome;
  final VoidCallback onStop;
  final AppRepository? repo;
  final void Function(GeoPoint point)? onLocationUpdate;
  final VoidCallback? onReroute;

  @override
  State<LiveGuidanceOverlay> createState() => _LiveGuidanceOverlayState();
}

class _LiveGuidanceOverlayState extends State<LiveGuidanceOverlay> {
  final _userLocation = UserLocation();
  StreamSubscription<GeoPoint>? _sub;
  Timer? _transferTimer;
  int _legIndex = 0;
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
      if (mounted && widget.repo?.isInBackground != true) {
        _checkNextTransfer();
      }
    });
  }

  Future<void> _checkNextTransfer() async {
    final repo = widget.repo;
    if (repo == null) return;
    final check = await const TransferConnectionVerifier().verifyNextTransfer(
      option: widget.outcome.option,
      currentLegIndex: _legIndex,
      tripUpdates: repo.tripUpdates,
    );
    if (!mounted || check == null) return;
    setState(() {
      _liveTransferCheck = check;
      if (check.status == TransferStatus.missed) {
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

  void _updateProgress(GeoPoint pos) {
    final legs = widget.outcome.option.legs;
    final leg = legs[_legIndex.clamp(0, legs.length - 1)];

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

    // Controlla eventuale coincidenza a rischio.
    if (_legIndex + 1 < legs.length) {
      final nextLeg = legs[_legIndex + 1];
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
    if (_legIndex < legs.length - 1 &&
        target != null &&
        pos.meters.distanceTo(target.meters) < 45) {
      TransitHaptics.medium();
      setState(() {
        _legIndex++;
        _remainingStops = null;
        _remainingWalkMeters = null;
        _nextStopHapticSent = false;
        _needsReroute = false;
        _liveTransferCheck = null;
      });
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
    final legs = widget.outcome.option.legs;
    final leg = legs[_legIndex.clamp(0, legs.length - 1)];
    final mins = (leg.duration.inSeconds / 60).ceil().clamp(1, 999);

    String instruction;
    if (leg.type == TripLegType.walk) {
      final dist = (_remainingWalkMeters ?? leg.distanceMeters).round();
      instruction = leg.toStop != null
          ? 'Cammina $dist m verso ${DisplayNames.stop(leg.toStop!)}'
          : 'Cammina $dist m verso ${widget.outcome.destinationTitle}';
    } else {
      final board =
          leg.fromStop != null ? DisplayNames.stop(leg.fromStop!) : 'fermata';
      final alight =
          leg.toStop != null ? DisplayNames.stop(leg.toStop!) : 'destinazione';
      if (_remainingStops == 1) {
        instruction = 'Preparati a scendere alla prossima fermata ($alight)!';
      } else if (_remainingStops != null && _remainingStops! > 1) {
        instruction =
            'A bordo ${leg.line?.shortName ?? ""} · Scendi tra $_remainingStops fermate a $alight';
      } else {
        instruction =
            'Prendi ${leg.line?.shortName ?? ""} a $board · Scendi a $alight';
      }
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: TransitColors.cardBackground(context),
        borderRadius: BorderRadius.circular(TransitSizes.radiusCard),
        border: Border.all(
          color: _remainingStops == 1
              ? TransitColors.statusWarning
              : TransitColors.brandGreen,
          width: 1.5,
        ),
        boxShadow: TransitSizes.elevationFab,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const TransitLiveWaveIcon(size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Guida attiva · Tappa ${_legIndex + 1}/${legs.length}',
                  style: TransitTypography.microBadge(context),
                ),
              ),
              if (_legIndex < legs.length - 1)
                TextButton(
                  onPressed: () {
                    TransitHaptics.selection();
                    setState(() {
                      _legIndex++;
                      _remainingStops = null;
                      _remainingWalkMeters = null;
                      _nextStopHapticSent = false;
                      _liveTransferCheck = null;
                    });
                    unawaited(_checkNextTransfer());
                  },
                  child: const Text('Avanti'),
                ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: TransitColors.statusDanger,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () {
                  TransitHaptics.medium();
                  widget.onStop();
                },
                child: const Text('Termina'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (leg.line case final l?) ...[
                LineBadge(line: l, height: 28),
                const SizedBox(width: 10),
              ] else
                const Padding(
                  padding: EdgeInsets.only(right: 10),
                  child: Icon(
                    Icons.directions_walk_rounded,
                    color: TransitColors.brandGreen,
                  ),
                ),
              Expanded(
                child: AnimatedSwitcher(
                  duration: TransitMotion.duration(context, TransitMotion.fast),
                  switchInCurve: TransitMotion.smooth,
                  transitionBuilder: (child, anim) {
                    if (TransitMotion.duration(context, TransitMotion.fast) ==
                        Duration.zero) {
                      return child;
                    }
                    final slide = Tween<Offset>(
                      begin: const Offset(0, 0.2),
                      end: Offset.zero,
                    ).animate(anim);
                    return FadeTransition(
                      opacity: anim,
                      child: SlideTransition(position: slide, child: child),
                    );
                  },
                  child: Text(
                    instruction,
                    key: ValueKey('$_legIndex:$instruction'),
                    style: TransitTypography.stopName(context)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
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
          AnimatedSwitcher(
            duration: TransitMotion.duration(context, TransitMotion.fast),
            child: _liveTransferCheck != null
                ? Padding(
                    key: ValueKey(_liveTransferCheck!.checkedAt),
                    padding: const EdgeInsets.only(top: 8),
                    child: _TransferStatusPill(check: _liveTransferCheck!),
                  )
                : const SizedBox.shrink(),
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
        ],
      ),
    );
  }
}
