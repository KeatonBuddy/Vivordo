import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../data/exercise_library.dart';
import '../utils/exercise_catalog.dart';

export '../utils/exercise_catalog.dart';

/// The default exercise list, served from Firestore so it can change without
/// an app release.
///
/// Firestore's disk cache (enabled by default, never cleared by this app)
/// serves the document offline, so a user who has fetched it once keeps it.
/// [prefetch] therefore runs at sign-in rather than when the picker opens.
class ExerciseCatalogService {
  ExerciseCatalogService._();

  static const _collection = 'exercise_catalog';
  static const _document = 'current';

  static List<WorkoutExerciseCatalogItem> _defaults = const [];
  static Map<String, List<ExerciseOptionGroup>> _options = const {};
  static bool _isLoaded = false;

  /// The default exercises, in catalog order: the Firestore catalog once
  /// [prefetch] succeeds, and the list built into the app until then (offline
  /// first launch, before the catalog is seeded).
  static List<WorkoutExerciseCatalogItem> get defaults =>
      _isLoaded ? _defaults : workoutExerciseCatalog;

  /// The preset option groups of the catalog exercise named [name] (any
  /// spelling exerciseNameKey matches), or none. Empty until [prefetch].
  static List<ExerciseOptionGroup> optionsFor(String name) =>
      _options[exerciseNameKey(name)] ?? const [];

  static final Set<String> _customKeys = {};
  static List<WorkoutExerciseCatalogItem>? _keyedDefaults;
  static Set<String> _defaultKeys = const {};

  /// Custom exercises loaded or saved, so [isExercise] knows them.
  static void rememberCustom(Iterable<String> names) =>
      _customKeys.addAll(names.map(exerciseNameKey));

  /// Whether [name] is a catalog or custom exercise in its own right, rather
  /// than one with options chosen.
  static bool isExercise(String name) {
    final list = defaults;
    if (!identical(list, _keyedDefaults)) {
      _keyedDefaults = list;
      _defaultKeys = {for (final e in list) exerciseNameKey(e.name)};
    }
    final key = exerciseNameKey(name);
    return _defaultKeys.contains(key) || _customKeys.contains(key);
  }

  /// Whether the catalog document was actually read.
  ///
  /// Distinct from `defaults.isEmpty`: a fetch failure and a genuinely empty
  /// catalog both leave [defaults] empty, but only the latter is loaded.
  /// Anything that writes to user data based on "not in the catalog" must
  /// check this first.
  static bool get isLoaded => _isLoaded;

  /// Reads the catalog once. Safe to call repeatedly; never throws.
  static Future<void> prefetch() async {
    if (_isLoaded) return;
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection(_collection)
          .doc(_document)
          .get();
      applySnapshot(exists: snapshot.exists, data: snapshot.data());
    } catch (error) {
      // Broad catch is intentional: this is a fire-and-forget boundary (called
      // unawaited from sign-in). Firestore.get() can throw FirebaseException,
      // PlatformException, or StateError if not initialized. All failures have
      // the same correct outcome: no defaults loaded, isLoaded stays false.
      // Catching Object prevents unhandled async errors in production.
      if (error is FirebaseException) {
        debugPrint('Exercise catalog fetch failed: ${error.code}');
      } else {
        debugPrint('Exercise catalog fetch failed: $error');
      }
    }
  }

  /// Applies a Firestore snapshot to the service state.
  ///
  /// Exposed for testing the state machine without a fake Firestore.
  /// Missing documents do not change state. A present document only counts
  /// as loaded if `exercises` is a List: a missing or malformed field (a
  /// hand-edit gone wrong, a partial seed) must not be mistaken for a
  /// legitimately empty catalog, since [isLoaded] gates writes to user data.
  @visibleForTesting
  static void applySnapshot({
    required bool exists,
    required Map<String, dynamic>? data,
  }) {
    if (!exists) return;
    if (data?['exercises'] is! List) return;
    _defaults = parseExerciseCatalog(data);
    _options = parseExerciseCatalogOptions(data);
    _isLoaded = true;
  }

  @visibleForTesting
  static void loadForTesting(List<WorkoutExerciseCatalogItem> items) {
    _defaults = List.unmodifiable(items);
    _isLoaded = true;
  }

  @visibleForTesting
  static void resetForTesting() {
    _defaults = const [];
    _options = const {};
    _isLoaded = false;
  }
}
