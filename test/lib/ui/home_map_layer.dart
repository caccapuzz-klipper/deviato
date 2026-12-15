import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../core/geo/projection.dart';
import '../core/pipeline/trip_planner.dart';
import '../core/sources/vehicles_source.dart';
import '../core/text/display_names.dart';
import '../data/app_repository.dart';
import 'cartina.dart';
import 'transit_theme.dart';

/// Mappa a schermo intero della Home: linee salvate, deviazioni, mezzi live
/// e anteprima multi-alternativa dell'itinerario pianificato stile Google Maps.
class HomeMapLayer extends StatelessWidget {
  const HomeMapLayer({
    required this.repo,
    required this.mapController,
    this.userLocation,
    this.previewOption,
    this.previewOptions = const [],
    this.selectedOptionIndex = 0,
    this.onSelectOption,
    this.originPoint,
    this.destinationPoint,
    this.topOverlayOffset = 104,
    super.key,
  });

  final AppRepository repo;
  final MapController mapController;
  final GeoPoint? userLocation;
  final TripOption? previewOption;
  final List<TripOption> previewOptions;
  final int selectedOptionIndex;
  final ValueChanged<int>? onSelectOption;
  final GeoPoint? originPoint;
  final GeoPoint? destinationPoint;
  final double topOverlayOffset;

  static const _torinoCenter = LatLng(45.0703, 7.6869);

  @override
  Widget build(BuildContext context) {
    final cartina = Cartina.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final effectiveOptions = previewOptions.isNotEmpty
        ? previewOptions
        : (previewOption != null ? [previewOption!] : const <TripOption>[]);
    final safeIdx = effectiveOptions.isEmpty
        ? 0
        : selectedOptionIndex.clamp(0, effectiveOptions.length - 1);

    return ListenableBuilder(
      listenable: Listenable.merge([repo, repo.vehiclesHub]),
      builder: (context, _) {
        final polylines = <Polyline>[];
        final baseMarkers = <Marker>[];
        final topMarkers = <Marker>[];

        if (userLocation != null) {
          baseMarkers.add(
            Marker(
              point: LatLng(userLocation!.lat, userLocation!.lon),
              width: 20,
              height: 20,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF007AFF),
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x44007AFF),
                      blurRadius: 8,
                      spreadRadius: 3,
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        if (effectiveOptions.isNotEmpty) {
          _buildMultiAlternativeLayers(
            context,
            effectiveOptions,
            safeIdx,
            cartina,
            polylines,
            baseMarkers,
            topMarkers,
          );
        } else {
          _buildWatchlistLayers(cartina, polylines);
        }

        _buildVehicleMarkers(
          baseMarkers,
          isDark,
          effectiveOptions.isNotEmpty ? effectiveOptions[safeIdx] : null,
        );

        final markers = [...baseMarkers, ...topMarkers];

        return Stack(
          children: [
            RepaintBoundary(
              child: FlutterMap(
                mapController: mapController,
                options: MapOptions(
                  initialCenter: userLocation != null
                      ? LatLng(userLocation!.lat, userLocation!.lon)
                      : _torinoCenter,
                  initialZoom: 13.2,
                  minZoom: 10.5,
                  maxZoom: 18.5,
                ),
                children: [
                  TileLayer(
                    urlTemplate: cartina.url,
                    subdomains: cartina.sottodomini,
                    retinaMode:
                        Cartina.carto && RetinaMode.isHighDensity(context),
                    userAgentPackageName: 'dev.tcdesign.deviato',
                  ),
                  if (polylines.isNotEmpty) PolylineLayer(polylines: polylines),
                  if (markers.isNotEmpty) MarkerLayer(markers: markers),
                ],
              ),
            ),
            // Attribuzione obbligatoria sempre visibile sotto la barra alta
            Positioned(
              top: topOverlayOffset,
              left: 12,
              child: IgnorePointer(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: cartina.fondoAttribuzione,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    cartina.attribuzione,
                    style: TextStyle(
                      fontSize: 10,
                      color: isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  void _buildWatchlistLayers(Cartina cartina, List<Polyline> polylines) {
    for (final line in repo.lines) {
      final status = repo.statusOf(line.routeId);
      if (status == null) continue;
      final shapes = status.allShapes.isNotEmpty
          ? status.allShapes
          : status.mainShapes;
      for (var i = 0; i < shapes.length; i++) {
        final s = shapes[i];
        if (s.points.length < 2) continue;
        polylines.add(
          Polyline(
            points: [for (final p in s.points) LatLng(p.lat, p.lon)],
            strokeWidth: 3.5,
            color: _lineColor(line.color, cartina.direzione(i))
                .withValues(alpha: 0.78),
          ),
        );
      }
      for (final rep in status.activeReports) {
        final dev = rep.deviatedGeometry;
        if (dev != null && dev.length >= 2) {
          polylines.add(
            Polyline(
              points: [for (final p in dev) LatLng(p.lat, p.lon)],
              strokeWidth: 4.5,
              color: cartina.deviazione,
            ),
          );
        }
      }
    }
  }

  void _buildMultiAlternativeLayers(
    BuildContext context,
    List<TripOption> options,
    int selectedIdx,
    Cartina cartina,
    List<Polyline> polylines,
    List<Marker> baseMarkers,
    List<Marker> topMarkers,
  ) {
    if (originPoint != null) {
      baseMarkers.add(_endpointPin(originPoint!, TransitColors.brandPrimary(context)));
    }
    if (destinationPoint != null) {
      baseMarkers.add(_endpointPin(destinationPoint!, TransitColors.statusDanger));
    }

    // 1. Disegna prima le alternative NON selezionate in blu tenue + callout cliccabile.
    for (var idx = 0; idx < options.length && idx < 4; idx++) {
      if (idx == selectedIdx) continue;
      final opt = options[idx];
      if (opt.isPureWalk) continue;
      for (final leg in opt.transitLegs) {
        if (leg.geometry.length < 2) continue;
        polylines.add(
          Polyline(
            points: [for (final p in leg.geometry) LatLng(p.lat, p.lon)],
            strokeWidth: 4.0,
            color: const Color(0x885E7CE2),
          ),
        );
      }
      final anchor = _calloutPoint(opt);
      if (anchor != null) {
        topMarkers.add(
          _routeCalloutMarker(
            context,
            opt,
            idx,
            selected: false,
            point: anchor,
          ),
        );
      }
    }

    // 2. Disegna l'itinerario selezionato sopra tutto, con colori pieni e fermate.
    final selected = options[selectedIdx];
    for (final leg in selected.legs) {
      if (leg.geometry.length < 2) continue;
      final pts = [for (final p in leg.geometry) LatLng(p.lat, p.lon)];
      if (leg.type == TripLegType.walk) {
        polylines.add(
          Polyline(
            points: pts,
            strokeWidth: 4.0,
            pattern: const StrokePattern.dotted(),
            color: const Color(0xFF5C6B73),
          ),
        );
      } else {
        final c = leg.hasDeviation
            ? cartina.deviazione
            : (leg.isMetroStatic
                ? const Color(0xFFD32F2F)
                : _lineColor(leg.line?.color, TransitColors.brandPrimary(context)));
        polylines.add(
          Polyline(
            points: pts,
            strokeWidth: 6.0,
            color: c,
          ),
        );
        if (leg.fromStop != null) {
          final label = leg.alternativeLines.length > 1
              ? leg.alternativeLines.map((l) => l.shortName).join(' / ')
              : (leg.line?.shortName ?? '');
          topMarkers.add(_stopPin(leg.fromStop!.position, label, c));
        }
        if (leg.toStop != null) {
          baseMarkers.add(
            _stopPin(
              leg.toStop!.position,
              '',
              c,
              stopName: DisplayNames.stop(leg.toStop!),
            ),
          );
        }
      }
    }

    final selAnchor = _calloutPoint(selected);
    if (selAnchor != null) {
      topMarkers.add(
        _routeCalloutMarker(
          context,
          selected,
          selectedIdx,
          selected: true,
          point: selAnchor,
        ),
      );
    }
  }

  LatLng? _calloutPoint(TripOption opt) {
    final legs = opt.transitLegs;
    if (legs.isEmpty) {
      final pts = opt.legs.firstOrNull?.geometry;
      if (pts == null || pts.isEmpty) return null;
      final mid = pts[pts.length ~/ 2];
      return LatLng(mid.lat, mid.lon);
    }
    final targetLeg = legs[legs.length ~/ 2];
    if (targetLeg.geometry.isEmpty) return null;
    final mid = targetLeg.geometry[targetLeg.geometry.length ~/ 2];
    return LatLng(mid.lat, mid.lon);
  }

  Marker _routeCalloutMarker(
    BuildContext context,
    TripOption opt,
    int index, {
    required bool selected,
    required LatLng point,
  }) {
    final mins = opt.totalDuration.inMinutes.clamp(1, 999);
    final freq = opt.primaryFrequencyMinutes;
    final subtitle = freq != null ? 'ogni $freq min' : null;
    final d = TransitMotion.duration(context, TransitMotion.fast);
    return Marker(
      point: point,
      width: 116,
      height: subtitle != null ? 54 : 42,
      alignment: Alignment.topCenter,
      child: Transform.translate(
        offset: const Offset(0, -10),
        child: GestureDetector(
        onTap: onSelectOption == null
            ? null
            : () {
                TransitHaptics.selection();
                onSelectOption!(index);
              },
        child: AnimatedScale(
          scale: selected ? 1.04 : 0.96,
          duration: d,
          curve: TransitMotion.snappy,
          child: AnimatedContainer(
            duration: d,
            curve: TransitMotion.smooth,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: selected ? TransitColors.etaPillBg : Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected
                    ? TransitColors.brandGreen
                    : const Color(0x55000000),
                width: selected ? 1.5 : 0.8,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x30000000),
                  blurRadius: 6,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$mins min',
                  style: TextStyle(
                    color: selected ? Colors.white : TransitColors.darkBase,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle,
                    style: TextStyle(
                      color:
                          selected ? Colors.white70 : const Color(0xFF555555),
                      fontSize: 9,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }

  void _buildVehicleMarkers(
    List<Marker> markers,
    bool isDark,
    TripOption? activeOption,
  ) {
    final hub = repo.vehiclesHub;
    final List<VehicleObservation> vehicles;
    if (activeOption != null) {
      final routeIds = {
        for (final l in activeOption.transitLegs)
          for (final alt in l.alternativeLines.isNotEmpty
              ? l.alternativeLines
              : [if (l.line != null) l.line!])
            alt.routeId,
      };
      vehicles = [
        for (final r in routeIds) ...hub.vehiclesForRoute(r),
      ];
    } else if (repo.lines.isNotEmpty) {
      vehicles = [
        for (final l in repo.lines) ...hub.vehiclesForRoute(l.routeId),
      ];
    } else {
      vehicles = hub.allVehicles.take(50).toList(growable: false);
    }

    for (final v in vehicles) {
      markers.add(
        Marker(
          point: LatLng(v.position.lat, v.position.lon),
          width: 26,
          height: 26,
          child: Container(
            decoration: BoxDecoration(
              color: TransitColors.brandGreen,
              shape: BoxShape.circle,
              border: Border.all(
                color: isDark ? TransitColors.darkBase : Colors.white,
                width: 2,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x40000000),
                  blurRadius: 4,
                  offset: Offset(0, 1),
                ),
              ],
            ),
            child: const Icon(
              Icons.directions_bus_rounded,
              size: 13,
              color: Colors.white,
            ),
          ),
        ),
      );
    }
  }

  Marker _stopPin(
    GeoPoint pos,
    String label,
    Color color, {
    String? stopName,
  }) =>
      Marker(
        point: LatLng(pos.lat, pos.lon),
        width: label.isEmpty ? (stopName != null ? 110 : 14) : 72,
        height: label.isEmpty ? (stopName != null ? 32 : 14) : 34,
        alignment: label.isEmpty ? Alignment.center : Alignment.topCenter,
        child: label.isEmpty
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(color: color, width: 3),
                    ),
                  ),
                  if (stopName != null)
                    Container(
                      margin: const EdgeInsets.only(top: 1),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        stopName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                ],
              )
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                child: Center(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
      );

  Marker _endpointPin(GeoPoint pos, Color color) => Marker(
        point: LatLng(pos.lat, pos.lon),
        width: 22,
        height: 22,
        child: Container(
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 3),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
          ),
        ),
      );

  static Color _lineColor(String? hex, Color fallback) {
    if (hex == null || hex.isEmpty) return fallback;
    final clean = hex.replaceAll('#', '');
    final parsed = int.tryParse(clean, radix: 16);
    if (parsed == null) return fallback;
    return Color(0xFF000000 | parsed);
  }
}
