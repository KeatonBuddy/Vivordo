import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:vivordo_health/screens/fitness_screen.dart';
import 'package:vivordo_health/src/services/exercise_catalog_service.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';

void main() {
  testWidgets('Details picks a group option from its pull-down row', (
    tester,
  ) async {
    ExerciseCatalogService.applySnapshot(
      exists: true,
      data: {
        'exercises': [
          {
            'n': 'Hammer Curl',
            'c': 'Arms',
            'o': [
              {
                'g': 'Position',
                'v': ['Seated', 'Standing'],
              },
              {
                'g': 'Equipment',
                'v': ['Dumbbell', 'Cable'],
              },
            ],
          },
        ],
      },
    );
    WorkoutExerciseCatalogItem? switched;
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => ChangeNotifierProvider(
          create: (_) => ThemeController(),
          child: child,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: workoutExerciseCardForTesting(
              initialExercise: {
                'name': 'Hammer Curl (Seated)',
                'category': 'Arms',
                'sets': [
                  {'lbs': '', 'reps': ''},
                ],
              },
              distance: ValueNotifier((km: null, loading: false)),
              onChanged: (_) {},
              onVariantChanged: (variant) => switched = variant,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();

    // A row per group, showing what's chosen.
    expect(find.text('Logs as Hammer Curl (Seated).'), findsOneWidget);
    expect(find.text('None'), findsOneWidget); // Equipment

    await tester.tap(find.byTooltip('Equipment'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cable').last);
    await tester.pumpAndSettle();
    expect(find.text('Logs as Hammer Curl (Seated, Cable).'), findsOneWidget);

    await tester.tap(find.byTooltip('Position'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('None').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(switched?.name, 'Hammer Curl (Cable)');
  });
}
