import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gtt_deviazioni/core/geo/projection.dart';
import 'package:gtt_deviazioni/core/models/transit.dart';
import 'package:gtt_deviazioni/core/pipeline/trip_planner.dart';
import 'package:gtt_deviazioni/data/app_repository.dart';
import 'package:gtt_deviazioni/data/fonte_dati.dart';
import 'package:gtt_deviazioni/data/settings.dart';
import 'package:gtt_deviazioni/ui/full_map_screen.dart';
import 'package:gtt_deviazioni/ui/line_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyFonte implements FonteDati {
  @override
  Future<Map<String, dynamic>?> scarica(String percorso) async => null;

  @override
  Future<Map<String, dynamic>?> salvato(String percorso) async => null;
}

void main() {
  const line = TransitLine(
    routeId: '3U',
    shortName: '3',
    longName: 'Vallette - Hermada',
    routeType: 0,
  );

  testWidgets(
      'LineScreen e FullMapScreen non mostrano schermate nere quando status è null',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repo = AppRepository(await Settings.load(), fonte: _EmptyFonte());

    await tester.pumpWidget(
      MaterialApp(
        home: LineScreen(repo: repo, line: line),
      ),
    );
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('Linea 3'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Riprova'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: FullMapScreen(repo: repo, line: line),
      ),
    );
    expect(find.byType(AppBar), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Riprova'), findsOneWidget);

    repo.dispose();
  });

  test('ActiveGuidanceController resta acceso finché non si chiama stop', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = AppRepository(await Settings.load(), fonte: _EmptyFonte());
    final g = repo.guidance;

    const p1 = GeoPoint(45.07, 7.68);
    const p2 = GeoPoint(45.06, 7.66);
    final option = TripOption(
      id: 'opt',
      legs: const [
        TripLeg(
          type: TripLegType.walk,
          duration: Duration(minutes: 4),
          distanceMeters: 280,
          geometry: [p1, p2],
        ),
        TripLeg(
          type: TripLegType.transit,
          duration: Duration(minutes: 12),
          distanceMeters: 2200,
          geometry: [p1, p2],
          line: line,
        ),
        TripLeg(
          type: TripLegType.walk,
          duration: Duration(minutes: 2),
          distanceMeters: 150,
          geometry: [p1, p2],
        ),
      ],
      totalDuration: Duration(minutes: 18),
      totalWalkMeters: 430,
      transfers: 0,
      hasAnyDeviation: false,
      hasSkippedStop: false,
      scoreMinutes: 18,
    );

    g.start(
      option: option,
      allOptions: [option],
      selectedIndex: 0,
      origin: p1,
      destination: p2,
      destinationTitle: 'Politecnico',
    );

    expect(g.isActive, isTrue);
    expect(g.isExpanded, isTrue);
    expect(g.currentLegIndex, 0);
    expect(g.canGoPrevious, isFalse);
    expect(g.canGoNext, isTrue);

    g.collapse();
    expect(g.isActive, isTrue);
    expect(g.isExpanded, isFalse);

    g.nextLeg();
    expect(g.currentLegIndex, 1);
    expect(g.canGoPrevious, isTrue);

    g.goToLeg(2);
    expect(g.currentLegIndex, 2);
    expect(g.canGoNext, isFalse);

    g.previousLeg();
    expect(g.currentLegIndex, 1);

    g.expand();
    expect(g.isExpanded, isTrue);

    g.stop();
    expect(g.isActive, isFalse);
    expect(g.currentLeg, isNull);

    repo.dispose();
  });
}
