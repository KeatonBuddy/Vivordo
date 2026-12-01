import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/utils/exercise_catalog.dart';

void main() {
  test('parses entries in document order', () {
    final items = parseExerciseCatalog({
      'version': 1,
      'exercises': [
        {'n': 'Zercher Squat', 'c': 'Legs'},
        {'n': 'Arnold Press', 'c': 'Shoulders'},
      ],
    });

    expect(items, hasLength(2));
    expect(items.first.name, 'Zercher Squat');
    expect(items.first.category, 'Legs');
    expect(items.last.name, 'Arnold Press');
  });

  test('returns empty for a null or malformed document', () {
    expect(parseExerciseCatalog(null), isEmpty);
    expect(parseExerciseCatalog({}), isEmpty);
    expect(parseExerciseCatalog({'exercises': 'not a list'}), isEmpty);
  });

  test('skips unusable entries but keeps the rest', () {
    final items = parseExerciseCatalog({
      'exercises': [
        {'n': 'Good Lift', 'c': 'Chest'},
        {'n': '   ', 'c': 'Chest'},
        {'c': 'Chest'},
        'not a map',
        {'n': 'Another Lift'},
      ],
    });

    expect(items.map((e) => e.name), ['Good Lift', 'Another Lift']);
    expect(items.last.category, 'Other', reason: 'missing category defaults');
  });

  test('trims surrounding whitespace on names and categories', () {
    final items = parseExerciseCatalog({
      'exercises': [
        {'n': '  Sled Push  ', 'c': '  Legs  '},
      ],
    });

    expect(items.single.name, 'Sled Push');
    expect(items.single.category, 'Legs');
  });

  test('exerciseNameKey ignores case, spacing and punctuation', () {
    expect(exerciseNameKey('Barbell Bench Press'), 'barbellbenchpress');
    expect(exerciseNameKey('barbell-bench  press'), 'barbellbenchpress');
    expect(exerciseNameKey('!!!'), isEmpty);
  });

  test('handles type-malformed name and category fields', () {
    final items = parseExerciseCatalog({
      'exercises': [
        {'n': 123, 'c': 'Chest'},
        {'n': 'Good Lift', 'c': 42},
        {'n': null},
        {'n': 'Valid Lift', 'c': 'Back'},
      ],
    });

    expect(items, hasLength(2));
    expect(items.first.name, 'Good Lift');
    expect(
      items.first.category,
      'Other',
      reason: 'non-String category defaults to Other',
    );
    expect(items.last.name, 'Valid Lift');
    expect(items.last.category, 'Back');
  });

  test('reads preset option groups in order, skipping unusable ones', () {
    final options = parseExerciseCatalogOptions({
      'exercises': [
        {
          'n': 'Bench Press',
          'c': 'Chest',
          'o': [
            {
              'g': 'Angle',
              'v': ['Flat', ' Incline ', 3],
            },
            {'g': 'Grip', 'v': []},
            {
              'g': 7,
              'v': ['x'],
            },
          ],
        },
        {'n': 'Plank', 'c': 'Core'},
      ],
    });

    expect(options.keys, ['benchpress']);
    expect(options['benchpress']!.single.name, 'Angle');
    expect(options['benchpress']!.single.options, ['Flat', 'Incline']);
  });

  test('options round-trip through the logged name', () {
    bool known(String name) => const {
      'benchpress',
      'plank',
      'romaniandeadlift',
      'romaniandeadliftrdl',
    }.contains(exerciseNameKey(name));
    ({String base, List<String> options}) split(String name) =>
        splitExerciseOptions(name, isExercise: known);

    final name = exerciseWithOptions('Bench Press', ['Incline', 'Pause']);
    expect(name, 'Bench Press (Incline, Pause)');
    expect(split(name).base, 'Bench Press');
    expect(split(name).options, ['Incline', 'Pause']);
    expect(exerciseWithOptions('Plank', const []), 'Plank');
    expect(split('Plank').options, isEmpty);
    // A custom exercise named with brackets is itself, not options.
    expect(split('Romanian Deadlift (RDL)').base, 'Romanian Deadlift (RDL)');
    // An old catalog name whose base isn't an exercise stays whole.
    expect(split('Cable hip abduction (leg behind body)').options, isEmpty);
  });

  test('a custom option cannot break the option list', () {
    expect(cleanExerciseOption('  tempo (3, 1) '), 'tempo 3 1');
    expect(cleanExerciseOption(' , '), '');
  });
}
