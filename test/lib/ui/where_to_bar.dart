import 'package:flutter/material.dart';

import '../data/settings.dart';
import 'transit_theme.dart';

/// Barra di ricerca unificata "Dove vai?" con chip rapidi per i luoghi salvati.
class WhereToBar extends StatelessWidget {
  const WhereToBar({
    required this.savedPlaces,
    required this.onSearchTap,
    required this.onQuickPlaceTap,
    super.key,
  });

  final List<SavedPlace> savedPlaces;
  final VoidCallback onSearchTap;
  final void Function(SavedPlace place) onQuickPlaceTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? TransitColors.surfaceDark2 : TransitColors.surfaceLight2;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TransitBouncingButton(
            onTap: () {
              TransitHaptics.light();
              onSearchTap();
            },
            child: Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
                border: Border.all(
                  color: TransitColors.separator(context),
                  width: TransitSizes.hairline,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    color: TransitColors.brandPrimary(context),
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Cerca un indirizzo, luogo o fermata',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: TransitColors.secondaryLabel(context),
                      ),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: TransitColors.brandPrimary(context)
                          .withValues(alpha: 0.16),
                      borderRadius:
                          BorderRadius.circular(TransitSizes.radiusPill),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.directions_rounded,
                          size: 14,
                          color: TransitColors.brandPrimary(context),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Percorsi',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: TransitColors.brandPrimary(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (savedPlaces.isNotEmpty) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < savedPlaces.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    _QuickPlaceChip(
                      place: savedPlaces[i],
                      onTap: () {
                        TransitHaptics.selection();
                        onQuickPlaceTap(savedPlaces[i]);
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _QuickPlaceChip extends StatelessWidget {
  const _QuickPlaceChip({
    required this.place,
    required this.onTap,
  });

  final SavedPlace place;
  final VoidCallback onTap;

  IconData _iconFor(String name) => switch (name) {
        'home' => Icons.home_rounded,
        'work' => Icons.work_rounded,
        'school' => Icons.school_rounded,
        _ => Icons.star_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: isDark ? TransitColors.surfaceDark2 : TransitColors.surfaceLight2,
      borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
      child: InkWell(
        borderRadius: BorderRadius.circular(TransitSizes.radiusPill),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _iconFor(place.iconName),
                size: 15,
                color: TransitColors.brandPrimary(context),
              ),
              const SizedBox(width: 6),
              Text(
                place.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: TransitColors.label(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
