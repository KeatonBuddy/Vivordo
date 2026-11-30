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
}
