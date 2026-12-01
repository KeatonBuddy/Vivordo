import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:vivordo_health/screens/fitness_screen.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/src/services/workout_service.dart';

void main() {
  test('a per-side set counts as its stronger side and round-trips', () {
    final set = WorkoutSetRecord.perSide(
      left: (weightLbs: 40, reps: 8),
      right: (weightLbs: 45, reps: 8),
    );
    expect((set.weightLbs, set.reps), (45.0, 8));
    final map = set.toMap();
    expect(map['left'], {'weightLbs': 40.0, 'reps': 8});
    expect(WorkoutSetRecord.sideFromMap(map['right']), (
      weightLbs: 45.0,
      reps: 8,
    ));
    expect(WorkoutSetRecord.sideFromMap({'weightLbs': 'x'}), isNull);
  });

  test('per-side drafts keep both sides through a resume', () {
    final draft = {
      'name': 'Dumbbell Row',
      'category': 'Back',
      'perSide': true,
      'sets': [
        {'lbs': '50', 'reps': '10', 'lbsRight': '50', 'repsRight': '9'},
      ],
    };
    final restored = roundTripWorkoutExerciseForTesting(
      Map<String, dynamic>.from(jsonDecode(jsonEncode(draft))),
    );
    expect(restored['perSide'], true);
    expect((restored['sets'] as List).single['repsRight'], '9');
  });

  test('last time per side starts the exercise per side', () {
    final restored = roundTripWorkoutExerciseForTesting(
      {'name': 'Lunge', 'category': 'Legs'},
      recoveredHistory: [
        WorkoutSetRecord.perSide(
          left: (weightLbs: 20, reps: 10),
          right: (weightLbs: 20, reps: 10),
        ),
      ],
    );
    expect(restored['perSide'], true);
  });

  testWidgets('the card shows a left and a right column per set', (
    tester,
  ) async {
    Map<String, dynamic>? latest;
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
                'name': 'Dumbbell Row',
                'category': 'Back',
                'perSide': true,
                'sets': [
                  {'lbs': '', 'reps': ''},
                ],
              },
              distance: ValueNotifier((km: null, loading: false)),
              onChanged: (json) => latest = json,
            ),
          ),
        ),
      ),
    );
    expect(find.text('LEFT'), findsOneWidget);
    expect(find.text('RIGHT'), findsOneWidget);
    expect(find.byType(TextFormField), findsNWidgets(4));
    await tester.enterText(find.byType(TextFormField).at(3), '9');
    expect((latest!['sets'] as List).single['repsRight'], '9');
  });

  testWidgets('drops log both sides; the superset row spans the card', (
    tester,
  ) async {
    tester.platformDispatcher.localeTestValue = const Locale('en', 'CA');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    Map<String, dynamic>? latest;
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
                'name': 'Dumbbell Row',
                'category': 'Back',
                'perSide': true,
                'superset': {'name': 'Curl', 'category': 'Arms'},
                'sets': [
                  {
                    'lbs': '40',
                    'reps': '8',
                    'lbsRight': '60',
                    'repsRight': '8',
                    'partner': {'lbs': '', 'reps': ''},
                  },
                ],
              },
              distance: ValueNotifier((km: null, loading: false)),
              onChanged: (json) => latest = json,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Add to set 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Drop set'));
    await tester.pumpAndSettle();
    final drop = (latest!['sets'] as List).single['drops'].single;
    expect((drop['lbs'], drop['lbsRight']), ('30', '45'));
    // Set and drop have four fields each, the superset row two.
    expect(find.byType(TextFormField), findsNWidgets(10));
    final set = tester.getRect(find.byType(TextFormField).at(0));
    final partner = tester.getRect(find.byType(TextFormField).at(8));
    expect(partner.left, set.left);
  });
}
