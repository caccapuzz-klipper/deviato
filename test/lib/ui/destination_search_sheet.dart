import 'dart:async';

import 'package:flutter/material.dart';

import '../core/geo/projection.dart';
import '../core/pipeline/place_search.dart';
import '../data/app_repository.dart';
import '../data/settings.dart';
import 'transit_theme.dart';

/// Risultato scelto dall'utente nella ricerca destinazione.
class DestinationSelection {
  const DestinationSelection({
    required this.title,
    required this.subtitle,
    required this.position,
  });

  final String title;
  final String subtitle;
  final GeoPoint position;
}

/// Foglio modale "Dove vuoi andare?" con ricerca debounced (Photon + IndiceFermate),
/// luoghi salvati (Casa, Lavoro, preferiti) e cronologia recente.
Future<DestinationSelection?> showDestinationSearchSheet(
  BuildContext context,
  AppRepository repo, {
  GeoPoint? userLocation,
}) {
  return showModalBottomSheet<DestinationSelection>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.9,
      child: _DestinationSearchSheet(
        repo: repo,
        userLocation: userLocation,
      ),
    ),
  );
}

class _DestinationSearchSheet extends StatefulWidget {
  const _DestinationSearchSheet({
    required this.repo,
    this.userLocation,
  });

  final AppRepository repo;
  final GeoPoint? userLocation;

  @override
  State<_DestinationSearchSheet> createState() =>
      _DestinationSearchSheetState();
}

class _DestinationSearchSheetState extends State<_DestinationSearchSheet> {
  final _controller = TextEditingController();
  late final PlaceSearchService _searchService =
      PlaceSearchService(http: widget.repo.http);

  Timer? _debounce;
  List<SearchPlace> _results = const [];
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    unawaited(widget.repo.caricaFermate());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final q = value.trim();
    if (q.isEmpty) {
      setState(() {
        _results = const [];
        _searching = false;
      });
      return;
    }

    setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 300), () async {
      final res = await _searchService.search(
        q,
        fermate: widget.repo.fermateRete,
        bias: widget.userLocation,
      );
      if (!mounted || _controller.text.trim() != q) return;
      setState(() {
        _results = res;
        _searching = false;
      });
    });
  }

  Future<void> _selectPlace({
    required String id,
    required String title,
    required String subtitle,
    required GeoPoint position,
  }) async {
    TransitHaptics.selection();
    await widget.repo.addRecentSearch(
      SavedPlace(
        id: id,
        label: title,
        address: subtitle,
        lat: position.lat,
        lon: position.lon,
      ),
    );
    if (!mounted) return;
    Navigator.pop(
      context,
      DestinationSelection(
        title: title,
        subtitle: subtitle,
        position: position,
      ),
    );
  }

  Future<void> _promptSavePlace(SearchPlace place) async {
    final choice = await showModalBottomSheet<({String label, String icon})>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const TransitSheetHandle(),
            ListTile(
              leading: const Icon(Icons.home_rounded, color: TransitColors.brandGreen),
              title: const Text('Salva come Casa'),
              onTap: () => Navigator.pop(ctx, (label: 'Casa', icon: 'home')),
            ),
            ListTile(
              leading: const Icon(Icons.work_rounded, color: TransitColors.brandGreen),
              title: const Text('Salva come Lavoro'),
              onTap: () => Navigator.pop(ctx, (label: 'Lavoro', icon: 'work')),
            ),
            ListTile(
              leading: const Icon(Icons.star_rounded, color: TransitColors.statusWarning),
              title: Text('Salva «${place.title}» nei preferiti'),
              onTap: () => Navigator.pop(ctx, (label: place.title, icon: 'star')),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    TransitHaptics.medium();
    await widget.repo.savePlace(
      SavedPlace(
        id: choice.icon == 'home' || choice.icon == 'work'
            ? 'preset:${choice.icon}'
            : place.id,
        label: choice.label,
        address: place.title,
        lat: place.position.lat,
        lon: place.position.lon,
        iconName: choice.icon,
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${choice.label} salvato nei luoghi rapidi')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim();
    return ListenableBuilder(
      listenable: widget.repo,
      builder: (context, _) {
        final saved = widget.repo.savedPlaces;
        final recents = widget.repo.recentSearches;

        return Column(
          children: [
            const TransitSheetHandle(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onChanged: _onQueryChanged,
                      decoration: InputDecoration(
                        hintText: 'Dove vuoi andare? (via, piazza, fermata)',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: query.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close),
                                onPressed: () {
                                  _controller.clear();
                                  _onQueryChanged('');
                                },
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Annulla'),
                  ),
                ],
              ),
            ),
            if (_searching) const LinearProgressIndicator(minHeight: 2),
            Expanded(
              child: query.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      children: [
                        if (saved.isNotEmpty) ...[
                          _sectionHeader(context, 'Luoghi salvati'),
                          for (final p in saved)
                            ListTile(
                              leading: CircleAvatar(
                                backgroundColor: TransitColors.brandGreen
                                    .withValues(alpha: 0.14),
                                child: Icon(
                                  _iconForName(p.iconName),
                                  color: TransitColors.brandGreen,
                                  size: 18,
                                ),
                              ),
                              title: Text(
                                p.label,
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                p.address,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: IconButton(
                                icon: const Icon(Icons.delete_outline, size: 18),
                                tooltip: 'Rimuovi luogo salvato',
                                onPressed: () =>
                                    widget.repo.removeSavedPlace(p.id),
                              ),
                              onTap: () => _selectPlace(
                                id: p.id,
                                title: p.label,
                                subtitle: p.address,
                                position: p.position,
                              ),
                            ),
                        ],
                        if (recents.isNotEmpty) ...[
                          _sectionHeader(context, 'Ricerche recenti'),
                          for (final r in recents)
                            ListTile(
                              leading: const Icon(Icons.history_rounded),
                              title: Text(r.label),
                              subtitle: Text(
                                r.address,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onTap: () => _selectPlace(
                                id: r.id,
                                title: r.label,
                                subtitle: r.address,
                                position: r.position,
                              ),
                            ),
                        ],
                        if (saved.isEmpty && recents.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'Cerca una via di Torino, un punto di interesse o un numero di fermata GTT. Puoi anche salvare Casa e Lavoro con la stellina.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: TransitColors.secondaryLabel(context),
                                height: 1.4,
                              ),
                            ),
                          ),
                      ],
                    )
                  : _results.isEmpty && !_searching
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'Nessun risultato per «$query» nell\'area GTT.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: TransitColors.secondaryLabel(context),
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          itemCount: _results.length,
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, indent: 64),
                          itemBuilder: (context, index) {
                            final place = _results[index];
                            return ListTile(
                              leading: CircleAvatar(
                                backgroundColor: place.kind == PlaceKind.stop
                                    ? TransitColors.brandGreen
                                        .withValues(alpha: 0.14)
                                    : TransitColors.secondarySurface(context),
                                child: Icon(
                                  place.kind == PlaceKind.stop
                                      ? Icons.directions_bus_rounded
                                      : Icons.place_rounded,
                                  color: place.kind == PlaceKind.stop
                                      ? TransitColors.brandGreen
                                      : TransitColors.label(context),
                                  size: 18,
                                ),
                              ),
                              title: Text(
                                place.title,
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                place.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: IconButton(
                                icon: const Icon(Icons.star_border_rounded),
                                tooltip: 'Salva luogo rapido',
                                onPressed: () => _promptSavePlace(place),
                              ),
                              onTap: () => _selectPlace(
                                id: place.id,
                                title: place.title,
                                subtitle: place.subtitle,
                                position: place.position,
                              ),
                            );
                          },
                        ),
            ),
          ],
        );
      },
    );
  }

  Widget _sectionHeader(BuildContext context, String title) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: TransitColors.secondaryLabel(context),
          ),
        ),
      );

  IconData _iconForName(String name) => switch (name) {
        'home' => Icons.home_rounded,
        'work' => Icons.work_rounded,
        'school' => Icons.school_rounded,
        _ => Icons.star_rounded,
      };
}
