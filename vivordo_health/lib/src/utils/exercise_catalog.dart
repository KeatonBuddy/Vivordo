/// One exercise offered by the workout builder.
typedef WorkoutExerciseCatalogItem = ({String name, String category});

/// Identity key for an exercise name. Case, spacing and punctuation are
/// ignored so "Barbell Bench Press" and "barbell-bench press" are one exercise.
String exerciseNameKey(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');

/// Reads the `exercise_catalog/current` document body.
///
/// Order is preserved: the Circle challenge picker renders the catalog
/// unsorted, so the stored order is what users see.
///
/// Never throws. A missing or malformed document yields an empty list, and a
/// single unusable entry is skipped rather than discarding the whole catalog.
/// Callers must not treat an empty result as "the catalog loaded and is
/// empty" — see ExerciseCatalogService.isLoaded.
List<WorkoutExerciseCatalogItem> parseExerciseCatalog(
  Map<String, dynamic>? data,
) {
  final raw = data?['exercises'];
  if (raw is! List) return const [];

  final items = <WorkoutExerciseCatalogItem>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    if (entry['n'] is! String) continue;
    final name = (entry['n'] as String).trim();
    if (name.isEmpty) continue;
    final category = (entry['c'] is String
        ? (entry['c'] as String).trim()
        : '');
    items.add((name: name, category: category.isEmpty ? 'Other' : category));
  }
  return List.unmodifiable(items);
}

/// A set of alternatives an exercise offers, e.g. Position: Seated, Standing.
/// A person picks at most one option from a group.
typedef ExerciseOptionGroup = ({String name, List<String> options});

/// Each catalog exercise's preset option groups, by [exerciseNameKey], read
/// from the `o` field of `exercise_catalog/current` entries:
/// `[{g: "Position", v: ["Seated", "Standing"]}, ...]`. Lenient like
/// [parseExerciseCatalog]: unusable groups and options are skipped.
Map<String, List<ExerciseOptionGroup>> parseExerciseCatalogOptions(
  Map<String, dynamic>? data,
) {
  final raw = data?['exercises'];
  if (raw is! List) return const {};
  final result = <String, List<ExerciseOptionGroup>>{};
  for (final entry in raw) {
    if (entry is! Map || entry['n'] is! String || entry['o'] is! List) {
      continue;
    }
    final groups = <ExerciseOptionGroup>[
      for (final group in entry['o'] as List)
        if (group is Map && group['g'] is String && group['v'] is List)
          if ([
                for (final option in group['v'] as List)
                  if (option is String && option.trim().isNotEmpty)
                    option.trim(),
              ]
              case final options when options.isNotEmpty)
            (name: (group['g'] as String).trim(), options: options),
    ];
    if (groups.isNotEmpty) {
      result[exerciseNameKey(entry['n'] as String)] = List.unmodifiable(groups);
    }
  }
  return Map.unmodifiable(result);
}

/// The name an exercise logs under with [options] chosen:
/// "Bench Press (Incline, Pause)", or just [base] with none.
String exerciseWithOptions(String base, Iterable<String> options) =>
    options.isEmpty ? base : '$base (${options.join(', ')})';

final _withOptions = RegExp(r'^(.+?) \(([^()]+)\)$');

/// Reverses [exerciseWithOptions]. A name is its own base when it has no
/// options, when [isExercise] knows the whole name (a custom "Romanian
/// Deadlift (RDL)"), or when it doesn't know the base (an old catalog name
/// like "Cable hip abduction (leg behind body)").
({String base, List<String> options}) splitExerciseOptions(
  String name, {
  required bool Function(String name) isExercise,
}) {
  final match = _withOptions.firstMatch(name.trim());
  if (match == null || isExercise(name) || !isExercise(match[1]!)) {
    return (base: name.trim(), options: const []);
  }
  return (
    base: match[1]!,
    options: [
      for (final option in match[2]!.split(','))
        if (option.trim().isNotEmpty) option.trim(),
    ],
  );
}

/// A custom option as typed, made safe for [exerciseWithOptions]: commas and
/// parentheses would split or end the option list, so they're dropped.
String cleanExerciseOption(String value) => value
    .replaceAll(RegExp(r'[(),]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();
