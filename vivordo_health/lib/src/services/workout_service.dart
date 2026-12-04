import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import 'package:vivordo_health/src/services/exercise_catalog_service.dart';
import 'package:vivordo_health/src/utils/personal_best.dart';

/// One side of a set logged per side (single arm or single leg).
typedef WorkoutSetSide = ({double weightLbs, int reps});

class WorkoutSetRecord {
  const WorkoutSetRecord({
    required this.weightLbs,
    required this.reps,
    this.loggedAt,
    this.left,
    this.right,
    this.drops = const [],
  });

  /// A set logged per side. [weightLbs] and [reps] hold the stronger side, so
  /// set counts and personal bests need no special case.
  factory WorkoutSetRecord.perSide({
    required WorkoutSetSide left,
    required WorkoutSetSide right,
    DateTime? loggedAt,
  }) {
    double score(WorkoutSetSide side) =>
        estimatedOneRepMax(weightLbs: side.weightLbs, reps: side.reps) ?? 0;
    final best = score(right) > score(left) ? right : left;
    return WorkoutSetRecord(
      weightLbs: best.weightLbs,
      reps: best.reps,
      loggedAt: loggedAt,
      left: left,
      right: right,
    );
  }

  final double weightLbs;
  final int reps;

  /// Drop set: lighter sets straight after this one, in order. Part of the
  /// same working set, so they never count as sets or personal bests.
  final List<WorkoutSetRecord> drops;

  /// When its reps were entered, which places each exercise on the heart
  /// rate graph. Null on workouts saved before it was recorded.
  final DateTime? loggedAt;

  /// Each side, when the set was logged per side; null otherwise.
  final WorkoutSetSide? left;
  final WorkoutSetSide? right;

  bool get isPerSide => left != null && right != null;

  static Map<String, dynamic> _sideMap(WorkoutSetSide side) => {
    'weightLbs': side.weightLbs,
    'reps': side.reps,
  };

  /// Reads a side written by [toMap]; null when absent or malformed.
  static WorkoutSetSide? sideFromMap(Object? value) {
    if (value is! Map) return null;
    final weight = value['weightLbs'];
    final reps = value['reps'];
    if (weight is! num || reps is! num || !weight.isFinite || !reps.isFinite) {
      return null;
    }
    return (weightLbs: weight.toDouble(), reps: reps.toInt());
  }

  Map<String, dynamic> toMap() => {
    'weightLbs': weightLbs,
    'reps': reps,
    // A string, not a Timestamp: this map is also JSON (Vivordo AI's
    // context, the in-progress draft).
    if (loggedAt != null) 'loggedAt': loggedAt!.toUtc().toIso8601String(),
    if (left != null) 'left': _sideMap(left!),
    if (right != null) 'right': _sideMap(right!),
    if (drops.isNotEmpty) 'drops': [for (final drop in drops) drop.toMap()],
  };

  /// A set map as [toMap] writes it; null without a weight and reps.
  static WorkoutSetRecord? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final weight = raw['weightLbs'];
    final reps = raw['reps'];
    if (weight is! num || reps is! num) return null;
    return WorkoutSetRecord(
      weightLbs: weight.toDouble(),
      reps: reps.toInt(),
      loggedAt: DateTime.tryParse(raw['loggedAt'] as String? ?? '')?.toLocal(),
      left: sideFromMap(raw['left']),
      right: sideFromMap(raw['right']),
      drops: [
        for (final drop in raw['drops'] as List? ?? const [])
          ?WorkoutSetRecord.fromMap(drop),
      ],
    );
  }
}

class WorkoutExerciseRecord {
  const WorkoutExerciseRecord({
    required this.name,
    required this.category,
    required this.sets,
    this.distanceKm,
    this.supersetWith,
    this.personalBest = false,
    this.personalBestEstimatedOneRepMax,
    this.previousBestEstimatedOneRepMax,
    this.personalBestWeightLbs,
    this.personalBestReps,
    this.currentAttemptEstimatedOneRepMax,
    this.previousAttemptEstimatedOneRepMax,
    this.currentAttemptWeightLbs,
    this.previousAttemptWeightLbs,
    this.currentAttemptReps,
    this.previousAttemptReps,
    this.attemptChangePercent,
    this.attemptTrend,
  });

  final String name;
  final String category;
  final List<WorkoutSetRecord> sets;
  final double? distanceKm;

  /// Done as a superset: one set of this straight after each set of the
  /// exercise named here, which comes just before it in the workout.
  final String? supersetWith;
  final bool personalBest;
  final double? personalBestEstimatedOneRepMax;
  final double? previousBestEstimatedOneRepMax;
  final double? personalBestWeightLbs;
  final int? personalBestReps;
  final double? currentAttemptEstimatedOneRepMax;
  final double? previousAttemptEstimatedOneRepMax;
  final double? currentAttemptWeightLbs;
  final double? previousAttemptWeightLbs;
  final int? currentAttemptReps;
  final int? previousAttemptReps;
  final double? attemptChangePercent;
  final ExerciseAttemptTrend? attemptTrend;

  Map<String, dynamic> toMap() => {
    'name': name,
    'category': category,
    'sets': sets.map((set) => set.toMap()).toList(growable: false),
    if (distanceKm != null) 'distanceKm': distanceKm,
    'supersetWith': ?supersetWith,
    'personalBest': personalBest,
    if (personalBestEstimatedOneRepMax != null)
      'personalBestEstimatedOneRepMax': personalBestEstimatedOneRepMax,
    if (previousBestEstimatedOneRepMax != null)
      'previousBestEstimatedOneRepMax': previousBestEstimatedOneRepMax,
    if (personalBestWeightLbs != null)
      'personalBestWeightLbs': personalBestWeightLbs,
    if (personalBestReps != null) 'personalBestReps': personalBestReps,
    if (currentAttemptEstimatedOneRepMax != null)
      'currentAttemptEstimatedOneRepMax': currentAttemptEstimatedOneRepMax,
    if (previousAttemptEstimatedOneRepMax != null)
      'previousAttemptEstimatedOneRepMax': previousAttemptEstimatedOneRepMax,
    if (currentAttemptWeightLbs != null)
      'currentAttemptWeightLbs': currentAttemptWeightLbs,
    if (previousAttemptWeightLbs != null)
      'previousAttemptWeightLbs': previousAttemptWeightLbs,
    if (currentAttemptReps != null) 'currentAttemptReps': currentAttemptReps,
    if (previousAttemptReps != null) 'previousAttemptReps': previousAttemptReps,
    if (attemptChangePercent != null)
      'attemptChangePercent': attemptChangePercent,
    if (attemptTrend != null) 'attemptTrend': attemptTrend!.name,
  };
}

class WorkoutTemplateExercise {
  const WorkoutTemplateExercise({
    required this.name,
    required this.category,
    this.sets,
    this.reps,
  });

  final String name;
  final String category;

  /// Optional targets, e.g. 3 sets of "8-10" reps (Vivordo AI routines).
  final int? sets;
  final String? reps;

  Map<String, dynamic> toMap() => {
    'name': name,
    'category': category,
    'sets': ?sets,
    'reps': ?reps,
  };
}

class WorkoutTemplate {
  const WorkoutTemplate({
    required this.id,
    required this.name,
    required this.exercises,
    required this.createdAt,
    this.fromVivordoAi = false,
  });

  final String id;
  final String name;
  final List<WorkoutTemplateExercise> exercises;
  final DateTime? createdAt;

  /// Suggested by Vivordo AI rather than saved from a workout.
  final bool fromVivordoAi;

  /// Total target sets, or null when no exercise has targets.
  int? get targetSets {
    final targeted = exercises.where((e) => e.sets != null);
    if (targeted.isEmpty) return null;
    return targeted.fold<int>(0, (total, e) => total + e.sets!);
  }

  factory WorkoutTemplate.fromDocument(
    DocumentSnapshot<Map<String, dynamic>> document,
  ) {
    final data = document.data() ?? const <String, dynamic>{};
    final exercises = (data['exercises'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (exercise) => WorkoutTemplateExercise(
            name: exercise['name'] as String? ?? '',
            category: exercise['category'] as String? ?? 'Other',
            sets: switch (exercise['sets']) {
              final num sets when sets >= 1 && sets <= 10 => sets.toInt(),
              _ => null,
            },
            reps: switch (exercise['reps']) {
              final String reps when reps.trim().isNotEmpty => reps.trim(),
              _ => null,
            },
          ),
        )
        .where((exercise) => exercise.name.trim().isNotEmpty)
        .toList(growable: false);
    return WorkoutTemplate(
      id: document.id,
      name: data['name'] as String? ?? 'Saved Workout',
      exercises: exercises,
      createdAt: (data['createdAt'] as Timestamp?)?.toDate(),
      fromVivordoAi: data['source'] == 'vivordo_ai',
    );
  }
}

class SavedWorkout {
  const SavedWorkout({
    required this.id,
    required this.completedAt,
    required this.durationSeconds,
    required this.exercises,
    required this.exerciseCount,
    required this.setCount,
    this.startedAt,
    this.activityName,
    this.activityCategory,
    this.customName,
  });

  final String id;
  final DateTime completedAt;

  /// Null on workouts written without it; [completedAt] minus the duration
  /// stands in.
  final DateTime? startedAt;
  final int durationSeconds;
  final List<WorkoutExerciseRecord> exercises;
  final int exerciseCount;
  final int setCount;
  final String? activityName;
  final String? activityCategory;

  /// The name the user gave it (Rename in the summary), over any other.
  final String? customName;

  WorkoutExerciseRecord? get primaryCardioOrSportExercise {
    for (final exercise in exercises) {
      if (exercise.category == 'Cardio' || exercise.category == 'Sports') {
        return exercise;
      }
    }
    return null;
  }

  String get displayName {
    final custom = customName?.trim();
    if (custom?.isNotEmpty == true) return custom!;
    final savedName = activityName?.trim();
    if (savedName?.isNotEmpty == true && savedName != 'Workout') {
      return savedName!;
    }
    return primaryCardioOrSportExercise?.name ??
        strengthWorkoutName(exercises) ??
        'Workout';
  }

  String? get displayCategory =>
      activityCategory ?? primaryCardioOrSportExercise?.category;

  /// This workout started at [start] and ended at [end] (Edit time).
  SavedWorkout withTime(DateTime start, DateTime end) => SavedWorkout(
    id: id,
    completedAt: end,
    durationSeconds: end.difference(start).inSeconds,
    exercises: exercises,
    exerciseCount: exerciseCount,
    setCount: setCount,
    startedAt: start,
    activityName: activityName,
    activityCategory: activityCategory,
    customName: customName,
  );

  /// When the last set was logged (its reps first typed), drops and superset
  /// rows included; null when no set has a time.
  DateTime? get lastSetAt => latestLoggedAt([
    for (final exercise in exercises)
      for (final set in exercise.sets) ...[set, ...set.drops],
  ]);

  SavedWorkout withCustomName(String? name) => SavedWorkout(
    id: id,
    completedAt: completedAt,
    durationSeconds: durationSeconds,
    exercises: exercises,
    exerciseCount: exerciseCount,
    setCount: setCount,
    startedAt: startedAt,
    activityName: activityName,
    activityCategory: activityCategory,
    customName: name,
  );

  List<String> get exerciseNames =>
      exercises.map((exercise) => exercise.name).toList(growable: false);

  int get personalBestCount =>
      exercises.where((exercise) => exercise.personalBest).length;

  factory SavedWorkout.fromDocument(
    DocumentSnapshot<Map<String, dynamic>> document,
  ) {
    final data = document.data() ?? const <String, dynamic>{};
    final rawExercises = data['exercises'] as List? ?? const [];
    final exercises = <WorkoutExerciseRecord>[];
    var calculatedSets = 0;
    for (final rawExercise in rawExercises.whereType<Map>()) {
      final name = rawExercise['name'] as String?;
      final rawSets = rawExercise['sets'] as List? ?? const [];
      calculatedSets += rawSets.length;
      final sets = <WorkoutSetRecord>[
        for (final rawSet in rawSets.whereType<Map>())
          WorkoutSetRecord.fromMap(rawSet) ??
              WorkoutSetRecord(
                weightLbs: (rawSet['weightLbs'] as num?)?.toDouble() ?? 0,
                reps: (rawSet['reps'] as num?)?.toInt() ?? 0,
              ),
      ];
      if (name != null && name.trim().isNotEmpty) {
        exercises.add(
          WorkoutExerciseRecord(
            name: name.trim(),
            category: rawExercise['category'] as String? ?? 'Other',
            sets: sets,
            distanceKm: (rawExercise['distanceKm'] as num?)?.toDouble(),
            supersetWith: rawExercise['supersetWith'] as String?,
            personalBest: rawExercise['personalBest'] == true,
            personalBestEstimatedOneRepMax:
                (rawExercise['personalBestEstimatedOneRepMax'] as num?)
                    ?.toDouble(),
            previousBestEstimatedOneRepMax:
                (rawExercise['previousBestEstimatedOneRepMax'] as num?)
                    ?.toDouble(),
            personalBestWeightLbs:
                (rawExercise['personalBestWeightLbs'] as num?)?.toDouble(),
            personalBestReps: (rawExercise['personalBestReps'] as num?)
                ?.toInt(),
            currentAttemptEstimatedOneRepMax:
                (rawExercise['currentAttemptEstimatedOneRepMax'] as num?)
                    ?.toDouble(),
            previousAttemptEstimatedOneRepMax:
                (rawExercise['previousAttemptEstimatedOneRepMax'] as num?)
                    ?.toDouble(),
            currentAttemptWeightLbs:
                (rawExercise['currentAttemptWeightLbs'] as num?)?.toDouble(),
            previousAttemptWeightLbs:
                (rawExercise['previousAttemptWeightLbs'] as num?)?.toDouble(),
            currentAttemptReps: (rawExercise['currentAttemptReps'] as num?)
                ?.toInt(),
            previousAttemptReps: (rawExercise['previousAttemptReps'] as num?)
                ?.toInt(),
            attemptChangePercent: (rawExercise['attemptChangePercent'] as num?)
                ?.toDouble(),
            attemptTrend: _parseExerciseAttemptTrend(
              rawExercise['attemptTrend'] as String?,
            ),
          ),
        );
      }
    }
    return SavedWorkout(
      id: document.id,
      completedAt:
          (data['completedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      startedAt: (data['startedAt'] as Timestamp?)?.toDate(),
      durationSeconds: (data['durationSeconds'] as num?)?.round() ?? 0,
      exercises: exercises,
      exerciseCount:
          (data['exerciseCount'] as num?)?.round() ?? rawExercises.length,
      setCount: (data['setCount'] as num?)?.round() ?? calculatedSets,
      activityName: data['activityName'] as String?,
      activityCategory: data['activityCategory'] as String?,
      customName: data['customName'] as String?,
    );
  }
}

/// A strength workout's name from what was trained, each exercise's muscle
/// group weighted by its sets: one group ("Chest", "Biceps"), Push, Pull,
/// Arms, Upper Body, Legs or Lower Body, or two joined ("Chest and Legs").
/// Worked out when shown, so older workouts are named too. Null without
/// strength exercises, so cardio and sports keep their activity names.
String? strengthWorkoutName(List<WorkoutExerciseRecord> exercises) {
  final sets = <String, int>{};
  for (final exercise in exercises) {
    final group = muscleGroupOf(exercise);
    if (group == null) continue;
    sets[group] = (sets[group] ?? 0) + math.max(exercise.sets.length, 1);
  }
  int count(List<String> groups) =>
      groups.fold(0, (total, group) => total + (sets[group] ?? 0));
  // A group "makes" the workout at 70% of its sets.
  bool most(int part, int whole) => part >= whole * .7;
  final legs = count(['Legs']);
  final core = count(['Core']);
  final upper = count([
    'Chest',
    'Back',
    'Shoulders',
    'Biceps',
    'Triceps',
    'Arms',
  ]);
  if (upper + legs == 0) return core > 0 ? 'Core' : null;

  String upperName() {
    for (final group in ['Chest', 'Back', 'Shoulders', 'Biceps', 'Triceps']) {
      if (most(sets[group] ?? 0, upper)) return group;
    }
    if (most(count(['Biceps', 'Triceps', 'Arms']), upper)) return 'Arms';
    if (most(count(['Chest', 'Shoulders', 'Triceps']), upper)) return 'Push';
    if (most(count(['Back', 'Biceps']), upper)) return 'Pull';
    return 'Upper Body';
  }

  // Core work alongside legs (a third of those sets or more) makes it a
  // lower-body day; with upper-body work it doesn't change the name.
  final lowerName = core * 3 >= legs + core ? 'Lower Body' : 'Legs';
  if (upper == 0 || most(legs, upper + legs)) return lowerName;
  if (legs == 0 || most(upper, upper + legs)) return upperName();
  return '${upperName()} and Legs';
}

/// An exercise's muscle group: Chest, Back, Shoulders, Biceps, Triceps,
/// Arms, Legs or Core; null for cardio and sports. The library files curls
/// and triceps work alike under "Arms", so the name tells them apart;
/// forearm and grip work stays "Arms".
String? muscleGroupOf(WorkoutExerciseRecord exercise) {
  switch (exercise.category) {
    case 'Chest' || 'Back' || 'Shoulders' || 'Legs' || 'Core':
      return exercise.category;
    case 'Arms':
      final name = exercise.name.toLowerCase();
      if (RegExp('wrist|forearm|finger|gripper|pinch|roller').hasMatch(name)) {
        return 'Arms';
      }
      if (RegExp(
        r'tricep|pushdown|skull|kickback|dip\b|close[ -]?grip|jm press|diamond',
      ).hasMatch(name)) {
        return 'Triceps';
      }
      return RegExp('curl|chin').hasMatch(name) ? 'Biceps' : 'Arms';
  }
  return null;
}

/// A day's `exercise_time` with [deltaMinutes] of app-recorded time (workouts
/// and logged activities) added to `workoutMinutes`. Health-synced minutes
/// live in `healthSum`, so a later sync replaces them without wiping these.
Map<String, dynamic> exerciseTimeWithAppMinutes(
  Map<String, dynamic>? exerciseTime,
  num deltaMinutes,
) {
  final current = exerciseTime ?? const <String, dynamic>{};
  final appMinutes = (current['workoutMinutes'] as num?)?.toDouble() ?? 0;
  final healthMinutes =
      (current['healthSum'] as num?)?.toDouble() ??
      (((current['sum'] as num?)?.toDouble() ?? 0) - appMinutes).clamp(
        0,
        double.infinity,
      );
  final updatedAppMinutes = (appMinutes + deltaMinutes).clamp(
    0,
    double.infinity,
  );
  return {
    ...current,
    'healthSum': healthMinutes,
    'workoutMinutes': updatedAppMinutes,
    'sum': healthMinutes + updatedAppMinutes,
    'unit': 'min',
    'dimension': 'activity',
  };
}

/// Finishing this long after the last set means the workout was left running.
const forgottenWorkoutGap = Duration(minutes: 30);

/// A rest after the last set, so ending there doesn't cut the workout short.
const restAfterLastSet = Duration(minutes: 5);

/// A workout's length for prompts: "4 h 12 min", "45 min".
String workoutLengthLabel(int seconds) {
  final minutes = (seconds / 60).round();
  if (minutes < 60) return '$minutes min';
  final rest = minutes % 60;
  return rest == 0 ? '${minutes ~/ 60} h' : '${minutes ~/ 60} h $rest min';
}

/// The latest [WorkoutSetRecord.loggedAt] of [sets], or null.
DateTime? latestLoggedAt(Iterable<WorkoutSetRecord> sets) {
  DateTime? latest;
  for (final set in sets) {
    final at = set.loggedAt;
    if (at != null && (latest == null || at.isAfter(latest))) latest = at;
  }
  return latest;
}

/// Where a workout finished at [finishedAt] probably really ended: a rest
/// after [lastSetAt], when Finish came [forgottenWorkoutGap] or more after
/// it. Null when it looks like it ended on time.
DateTime? forgottenWorkoutEnd(DateTime? lastSetAt, DateTime finishedAt) {
  if (lastSetAt == null) return null;
  if (finishedAt.difference(lastSetAt) < forgottenWorkoutGap) return null;
  return lastSetAt.add(restAfterLastSet);
}

/// [exerciseTimeWithAppMinutes] as increments: no read first, so it works
/// offline. The next Health sync recalculates healthSum and sum anyway.
Map<String, dynamic> exerciseTimeIncrement(num deltaMinutes) => {
  'healthSum': FieldValue.increment(0),
  'workoutMinutes': FieldValue.increment(deltaMinutes),
  'sum': FieldValue.increment(deltaMinutes),
  'unit': 'min',
  'dimension': 'activity',
};

/// Waits briefly for [commit] to reach the server. Offline, Firestore keeps
/// the write on the phone (across restarts) and sends it when back online, so
/// a timeout means saved but not yet synced (false), not failed.
Future<bool> syncedOrQueued(Future<void> commit) async {
  try {
    await commit.timeout(const Duration(seconds: 4));
    return true;
  } on TimeoutException {
    unawaited(
      commit.then(
        (_) {},
        onError: (Object error) => debugPrint('Queued write failed: $error'),
      ),
    );
    return false;
  }
}

/// [reference] from the server, or the phone's copy when offline. Null when
/// neither has it: unknown, which is not the same as missing.
Future<DocumentSnapshot<Map<String, dynamic>>?> _readOrNull(
  DocumentReference<Map<String, dynamic>> reference,
) async {
  try {
    return await reference.get();
  } catch (_) {
    return null;
  }
}

/// Whether an account's personal bests and "vs last time" comparisons must
/// be rebuilt from its workout history: on a new rebuild version, or after
/// a save that couldn't look up the previous lifts (offline), stamped
/// `personalBestsStaleAt`, newer than the last rebuild.
///
/// ponytail: a stale workout that syncs while a rebuild is between reading
/// and committing gets a stamp just before `personalBestBackfilledAt` and is
/// missed until the next stale save; record the rebuild's read time if
/// that ever shows up.
@visibleForTesting
bool personalBestsNeedRebuild(Map<String, dynamic>? user, int version) {
  final done = (user?['personalBestBackfillVersion'] as num?)?.toInt() ?? 0;
  if (done < version) return true;
  final stale = user?['personalBestsStaleAt'];
  if (stale is! Timestamp) return false;
  final rebuilt = user?['personalBestBackfilledAt'];
  return rebuilt is! Timestamp || stale.compareTo(rebuilt) > 0;
}

class WorkoutService {
  const WorkoutService._();

  static const int _legacyExerciseMinutesMigrationVersion = 1;
  // 4: rebuild once for workouts saved offline before stale saves were
  // stamped, which have no comparisons or personal bests.
  static const int _personalBestBackfillVersion = 4;

  static Future<int>? _legacyExerciseMinutesMigration;
  static String? _legacyExerciseMinutesMigrationUserId;
  static Future<int>? _personalBestBackfill;
  static String? _personalBestBackfillUserId;

  static Future<int> backfillPersonalBestsOnce() {
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId == null) return Future.value(0);
    if (_personalBestBackfillUserId != userId) {
      _personalBestBackfillUserId = userId;
      _personalBestBackfill = null;
    }
    return _personalBestBackfill ??= _runPersonalBestBackfill(userId);
  }

  static Future<int> _runPersonalBestBackfill(String userId) async {
    try {
      return await _backfillPersonalBests(userId);
    } catch (_) {
      if (_personalBestBackfillUserId == userId) {
        _personalBestBackfill = null;
      }
      rethrow;
    }
  }

  static Future<int> _backfillPersonalBests(String userId) async {
    final db = FirebaseFirestore.instance;
    final userReference = db.collection('users').doc(userId);
    // Server only: offline, the phone's cache can hold part of the history,
    // and rebuilding from that would erase real bests. It throws instead and
    // is retried next time.
    const server = GetOptions(source: Source.server);
    final userSnapshot = await userReference.get(server);
    if (!personalBestsNeedRebuild(
      userSnapshot.data(),
      _personalBestBackfillVersion,
    )) {
      return 0;
    }

    final workouts = await userReference
        .collection('workouts')
        .orderBy('completedAt')
        .get(server);
    final currentRecords = <String, _StoredPersonalBest>{};
    final latestAttempts = <String, _StoredExerciseAttempt>{};
    final workoutUpdates = <_PersonalBestWorkoutUpdate>[];

    for (final workout in workouts.docs) {
      final data = workout.data();
      final completedAt =
          (data['completedAt'] as Timestamp?)?.toDate() ??
          (data['startedAt'] as Timestamp?)?.toDate() ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final rawExercises = data['exercises'] as List? ?? const [];
      final exerciseMaps = rawExercises
          .whereType<Map>()
          .map((exercise) => Map<String, dynamic>.from(exercise))
          .toList(growable: false);
      final candidates = _bestCandidatesForRawExercises(exerciseMaps);
      final personalBestExerciseIndexes = <int>{};
      final previousRecords = <String, _StoredPersonalBest?>{};
      final previousAttempts = <String, _StoredExerciseAttempt?>{
        for (final normalizedName in candidates.keys)
          normalizedName: latestAttempts[normalizedName],
      };
      var personalBestCount = 0;

      for (final entry in candidates.entries) {
        // Supersets never count as personal bests.
        if (isSupersetComparisonKey(entry.key)) continue;
        final candidate = entry.value;
        final previous = currentRecords[entry.key];
        previousRecords[entry.key] = previous;
        final isPersonalBest = isNewPersonalBest(
          candidateEstimatedOneRepMax: candidate.performance.estimatedOneRepMax,
          previousEstimatedOneRepMax: previous?.performance.estimatedOneRepMax,
        );
        if (!isPersonalBest) continue;
        personalBestExerciseIndexes.add(candidate.exerciseIndex);
        personalBestCount++;
        currentRecords[entry.key] = _StoredPersonalBest(
          exerciseName: candidate.exerciseName,
          normalizedName: entry.key,
          performance: candidate.performance,
          workoutId: workout.id,
          achievedAt: completedAt,
        );
      }

      final updatedExercises = <Map<String, dynamic>>[];
      final names = [for (final e in exerciseMaps) e['name'] as String? ?? ''];
      final supersetWith = [
        for (final e in exerciseMaps) e['supersetWith'] as String?,
      ];
      for (var index = 0; index < exerciseMaps.length; index++) {
        final exercise = exerciseMaps[index];
        final normalizedName = exerciseComparisonKey(
          names,
          supersetWith,
          index,
        );
        final candidate = candidates[normalizedName];
        final updated = _withoutPersonalBestMetadata(exercise);
        final isPersonalBest = personalBestExerciseIndexes.contains(index);
        updated['personalBest'] = isPersonalBest;
        if (candidate != null && candidate.exerciseIndex == index) {
          _addExerciseAttemptMetadata(
            updated,
            candidate.performance,
            previousPerformance: previousAttempts[normalizedName]?.performance,
          );
        }
        if (isPersonalBest && candidate != null) {
          _addPersonalBestMetadata(
            updated,
            candidate.performance,
            previousEstimatedOneRepMax:
                previousRecords[normalizedName]?.performance.estimatedOneRepMax,
          );
        }
        updatedExercises.add(updated);
      }
      for (final entry in candidates.entries) {
        latestAttempts[entry.key] = _StoredExerciseAttempt(
          exerciseName: entry.value.exerciseName,
          normalizedName: entry.key,
          performance: entry.value.performance,
          workoutId: workout.id,
          completedAt: completedAt,
        );
      }
      workoutUpdates.add(
        _PersonalBestWorkoutUpdate(
          reference: workout.reference,
          exercises: updatedExercises,
          personalBestCount: personalBestCount,
        ),
      );
    }

    var batch = db.batch();
    var operationCount = 0;
    Future<void> commitIfFull() async {
      if (operationCount < 400) return;
      await batch.commit();
      batch = db.batch();
      operationCount = 0;
    }

    for (final update in workoutUpdates) {
      batch.update(update.reference, {
        'exercises': update.exercises,
        'personalBestCount': update.personalBestCount,
        'personalBestVersion': _personalBestBackfillVersion,
        'exerciseComparisonVersion': 2,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      operationCount++;
      await commitIfFull();
    }
    for (final record in currentRecords.values) {
      final reference = userReference
          .collection('exercise_personal_bests')
          .doc(Uri.encodeComponent(record.normalizedName));
      batch.set(reference, record.toMap(), SetOptions(merge: true));
      operationCount++;
      await commitIfFull();
    }
    for (final attempt in latestAttempts.values) {
      final reference = userReference
          .collection('exercise_latest_attempts')
          .doc(Uri.encodeComponent(attempt.normalizedName));
      batch.set(reference, attempt.toMap(), SetOptions(merge: true));
      operationCount++;
      await commitIfFull();
    }
    batch.set(userReference, {
      'personalBestBackfillVersion': _personalBestBackfillVersion,
      'personalBestBackfilledAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    operationCount++;
    if (operationCount > 0) await batch.commit();
    return workoutUpdates.length;
  }

  /// Adds legacy workout durations to the daily exercise-time metric.
  ///
  /// Workouts saved before exercise-goal integration do not contain
  /// `exerciseGoalDay`. Each transaction re-checks that field and writes it
  /// alongside the daily total, making this safe to retry without counting a
  /// workout twice.
  static Future<int> migrateLegacyExerciseMinutesOnce() {
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId == null) return Future.value(0);
    if (_legacyExerciseMinutesMigrationUserId != userId) {
      _legacyExerciseMinutesMigrationUserId = userId;
      _legacyExerciseMinutesMigration = null;
    }
    return _legacyExerciseMinutesMigration ??=
        _runLegacyExerciseMinutesMigration(userId);
  }

  static Future<int> _runLegacyExerciseMinutesMigration(String userId) async {
    try {
      return await _migrateLegacyExerciseMinutes(userId);
    } catch (_) {
      if (_legacyExerciseMinutesMigrationUserId == userId) {
        _legacyExerciseMinutesMigration = null;
      }
      rethrow;
    }
  }

  static Future<int> _migrateLegacyExerciseMinutes(String userId) async {
    final db = FirebaseFirestore.instance;
    final userReference = db.collection('users').doc(userId);
    final userSnapshot = await userReference.get();
    if (((userSnapshot.data()?['exerciseMinutesBackfillVersion'] as num?)
                ?.toInt() ??
            0) >=
        _legacyExerciseMinutesMigrationVersion) {
      return 0;
    }

    final workouts = await userReference.collection('workouts').get();
    var migrated = 0;

    for (final workout in workouts.docs) {
      final data = workout.data();
      if (data['exerciseGoalDay'] != null) continue;
      final durationSeconds = (data['durationSeconds'] as num?)?.round() ?? 0;
      final completedAt =
          (data['completedAt'] as Timestamp?)?.toDate() ??
          (data['startedAt'] as Timestamp?)?.toDate();
      if (durationSeconds <= 0 || completedAt == null) continue;

      final migratedWorkout = await db.runTransaction<bool>((
        transaction,
      ) async {
        final freshWorkout = await transaction.get(workout.reference);
        final freshData = freshWorkout.data();
        if (freshData == null || freshData['exerciseGoalDay'] != null) {
          return false;
        }

        final freshDurationSeconds =
            (freshData['durationSeconds'] as num?)?.round() ?? 0;
        final freshCompletedAt =
            (freshData['completedAt'] as Timestamp?)?.toDate() ??
            (freshData['startedAt'] as Timestamp?)?.toDate();
        if (freshDurationSeconds <= 0 || freshCompletedAt == null) return false;

        final goalMinutes = (freshDurationSeconds / 60).ceil();
        final goalDay = localDayKey(freshCompletedAt);
        final dailyReference = userReference
            .collection('metrics_daily')
            .doc(goalDay);
        final dailySnapshot = await transaction.get(dailyReference);

        transaction.update(workout.reference, {
          'exerciseGoalDay': goalDay,
          'exerciseGoalMinutes': goalMinutes,
          'exerciseMinutesBackfilledAt': FieldValue.serverTimestamp(),
        });
        transaction.set(dailyReference, {
          'exercise_time': exerciseTimeWithAppMinutes(
            dailySnapshot.data()?['exercise_time'] as Map<String, dynamic>?,
            goalMinutes,
          ),
          'date': goalDay,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        return true;
      });
      if (migratedWorkout) migrated++;
    }

    await userReference.set({
      'exerciseMinutesBackfillVersion': _legacyExerciseMinutesMigrationVersion,
      'exerciseMinutesBackfilledAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    return migrated;
  }

  static int calculateCurrentStreak(List<SavedWorkout> workouts) {
    if (workouts.isEmpty) return 0;
    final workoutDays = workouts.map((workout) {
      final local = workout.completedAt.toLocal();
      return DateTime(local.year, local.month, local.day);
    }).toSet();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var cursor = workoutDays.contains(today)
        ? today
        : today.subtract(const Duration(days: 1));
    if (!workoutDays.contains(cursor)) return 0;

    var streak = 0;
    while (workoutDays.contains(cursor)) {
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return streak;
  }

  static Stream<List<SavedWorkout>> watchRecent({int limit = 3}) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return Stream.value(const []);
    return FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .orderBy('completedAt', descending: true)
        .limit(limit)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(SavedWorkout.fromDocument)
              .toList(growable: false),
        );
  }

  static Stream<List<WorkoutTemplate>> watchTemplates() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return Stream.value(const []);
    return FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workout_templates')
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(WorkoutTemplate.fromDocument)
              .toList(growable: false),
        );
  }

  static Future<String> saveTemplate({
    required String name,
    required List<WorkoutTemplateExercise> exercises,
    bool fromVivordoAi = false,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before saving a workout.');
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Workout name is required.');
    if (exercises.isEmpty) {
      throw ArgumentError('Add at least one exercise before saving.');
    }
    final document = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workout_templates')
        .doc();
    // Offline this returns after a few seconds and syncs later.
    await syncedOrQueued(
      document.set({
        'name': cleanName,
        'exerciseCount': exercises.length,
        'exercises': exercises
            .map((exercise) => exercise.toMap())
            .toList(growable: false),
        if (fromVivordoAi) 'source': 'vivordo_ai',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }),
    );
    return document.id;
  }

  static Future<void> deleteTemplate(String templateId) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw StateError('Sign in before deleting a workout.');
    }
    final cleanId = templateId.trim();
    if (cleanId.isEmpty) {
      throw ArgumentError('Workout template ID is required.');
    }
    await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workout_templates')
        .doc(cleanId)
        .delete();
  }

  static Stream<List<SavedWorkout>> watchAll() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return Stream.value(const []);
    return FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .orderBy('completedAt', descending: true)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(SavedWorkout.fromDocument)
              .toList(growable: false),
        );
  }

  static Stream<List<SavedWorkout>> watchBetween({
    required DateTime start,
    required DateTime end,
  }) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return Stream.value(const []);
    return FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .where(
          'completedAt',
          isGreaterThanOrEqualTo: Timestamp.fromDate(start),
          isLessThan: Timestamp.fromDate(end),
        )
        .orderBy('completedAt', descending: true)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(SavedWorkout.fromDocument)
              .toList(growable: false),
        );
  }

  static Future<List<SavedWorkout>> loadRecent({int limit = 12}) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return const [];
    final snapshot = await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .orderBy('completedAt', descending: true)
        .limit(limit)
        .get();
    return snapshot.docs.map(SavedWorkout.fromDocument).toList(growable: false);
  }

  static Future<List<WorkoutTemplateExercise>> loadCustomExercises() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return const [];
    final snapshot = await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('custom_exercises')
        .get();
    final custom = snapshot.docs
        .map((document) {
          final data = document.data();
          final name = (data['name'] as String? ?? '').trim();
          final category = (data['category'] as String? ?? 'Other').trim();
          return WorkoutTemplateExercise(
            name: name,
            category: category.isEmpty ? 'Other' : category,
          );
        })
        .where((exercise) => exercise.name.isNotEmpty)
        .toList(growable: false);
    ExerciseCatalogService.rememberCustom(custom.map((e) => e.name));
    return custom;
  }

  /// The options this user has added to the exercise [base] beyond its
  /// presets, in the order added. Stored on the user document as
  /// `exerciseOptions.<exerciseNameKey(base)>`.
  static Future<List<String>> loadExerciseOptions(String base) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return const [];
    final doc = await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .get();
    final saved =
        (doc.data()?['exerciseOptions'] as Map?)?[exerciseNameKey(base)];
    return saved is List ? saved.whereType<String>().toList() : const [];
  }

  /// Remembers [option] for [base] so Details offers it next time.
  static Future<void> saveExerciseOption(String base, String option) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    await FirebaseFirestore.instance.collection('users').doc(user.uid).update({
      FieldPath(['exerciseOptions', exerciseNameKey(base)]):
          FieldValue.arrayUnion([option]),
    });
  }

  static Future<void> saveCustomExercise({
    required String name,
    required String category,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw StateError('Sign in before creating a custom exercise.');
    }
    final cleanName = name.trim();
    if (cleanName.isEmpty) throw ArgumentError('Exercise name is required.');
    ExerciseCatalogService.rememberCustom([cleanName]);
    final cleanCategory = category.trim().isEmpty ? 'Other' : category.trim();
    final normalizedName = cleanName.toLowerCase();
    final collection = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('custom_exercises');
    final existing = await collection
        .where('normalizedName', isEqualTo: normalizedName)
        .limit(1)
        .get();
    final document = existing.docs.isEmpty
        ? collection.doc()
        : existing.docs.first.reference;
    await document.set({
      'name': cleanName,
      'normalizedName': normalizedName,
      'category': cleanCategory,
      'updatedAt': FieldValue.serverTimestamp(),
      if (existing.docs.isEmpty) 'createdAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// The name each of [bases] was most recently logged under, options
  /// included ("Bench Press (Incline)"), by exerciseNameKey of the base.
  /// Bases never logged with options are left out.
  static Future<Map<String, String>> loadLatestVariants(
    Iterable<String> bases,
  ) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return const {};
    final requested = bases.map(exerciseNameKey).toSet()..remove('');
    if (requested.isEmpty) return const {};
    final snapshot = await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .orderBy('completedAt', descending: true)
        .limit(100)
        .get();
    final seen = <String>{};
    final latest = <String, String>{};
    for (final document in snapshot.docs) {
      for (final exercise in SavedWorkout.fromDocument(document).exercises) {
        final split = splitExerciseOptions(
          exercise.name,
          isExercise: ExerciseCatalogService.isExercise,
        );
        final key = exerciseNameKey(split.base);
        // The most recent log wins, even one without options.
        if (!requested.contains(key) || !seen.add(key)) continue;
        if (split.options.isNotEmpty) latest[key] = exercise.name.trim();
      }
      if (seen.length == requested.length) break;
    }
    return latest;
  }

  static Future<Map<String, List<WorkoutSetRecord>>> loadLatestExerciseSets(
    Iterable<String> exerciseNames,
  ) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return const {};
    final requested = {
      for (final name in exerciseNames)
        if (name.trim().isNotEmpty) name.trim().toLowerCase(),
    };
    if (requested.isEmpty) return const {};
    final snapshot = await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .orderBy('completedAt', descending: true)
        .limit(100)
        .get();
    final latest = <String, List<WorkoutSetRecord>>{};
    for (final document in snapshot.docs) {
      final workout = SavedWorkout.fromDocument(document);
      for (final exercise in workout.exercises) {
        final key = exercise.name.trim().toLowerCase();
        if (requested.contains(key) &&
            !latest.containsKey(key) &&
            exercise.sets.isNotEmpty) {
          latest[key] = exercise.sets;
        }
      }
      if (latest.length == requested.length) break;
    }
    return latest;
  }

  /// Whether this account already has the workout [id].
  static Future<bool> exists(String id) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return false;
    final snapshot = await _readOrNull(
      FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('workouts')
          .doc(id),
    );
    return snapshot?.exists ?? false;
  }

  /// False when deleted on the phone but still waiting to sync.
  /// Saves the name the user typed for a workout; an empty one goes back to
  /// the generated name. A workout shared to Circle shows it there too.
  /// Returns whether it reached the server (false: queued offline).
  static Future<bool> rename(String workoutId, String name) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before renaming a workout.');
    final db = FirebaseFirestore.instance;
    final userReference = db.collection('users').doc(user.uid);
    final workoutReference = userReference
        .collection('workouts')
        .doc(workoutId);
    final snapshot = await _readOrNull(workoutReference);
    final clean = name.trim();
    final batch = db.batch()
      ..update(workoutReference, {
        'customName': clean.isEmpty ? FieldValue.delete() : clean,
      });
    if (snapshot?.data()?['shareToCircle'] == true) {
      final shown = clean.isNotEmpty
          ? clean
          : SavedWorkout.fromDocument(
              snapshot!,
            ).withCustomName(null).displayName;
      batch.update(userReference.collection('circle_activity').doc(workoutId), {
        'name': shown,
      });
    }
    return syncedOrQueued(batch.commit());
  }

  static Future<bool> delete(String workoutId) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before deleting a workout.');
    if (workoutId.trim().isEmpty) {
      throw ArgumentError('Workout ID is required.');
    }
    final db = FirebaseFirestore.instance;
    final workoutReference = db
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .doc(workoutId);
    final circleActivityReference = db
        .collection('users')
        .doc(user.uid)
        .collection('circle_activity')
        .doc(workoutId);
    // A batch, not a transaction, so it works offline; the workout is read
    // from the phone's copy (it was just on screen) to undo its minutes.
    final workoutData = (await _readOrNull(workoutReference))?.data();
    final goalDay = workoutData?['exerciseGoalDay'] as String?;
    final goalMinutes =
        (workoutData?['exerciseGoalMinutes'] as num?)?.toInt() ?? 0;
    final batch = db.batch()
      ..delete(workoutReference)
      ..delete(circleActivityReference);
    if (goalDay != null && goalMinutes > 0) {
      batch.set(
        db
            .collection('users')
            .doc(user.uid)
            .collection('metrics_daily')
            .doc(goalDay),
        {
          'exercise_time': exerciseTimeIncrement(-goalMinutes),
          'date': goalDay,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }
    return syncedOrQueued(batch.commit());
  }

  /// Changes when the workout [workoutId] started and ended (Edit time): its
  /// length, its activity minutes (moved to the new day if it changed) and
  /// its Circle post. Effort and Capacity recompute from these writes.
  /// Returns whether it reached the server (false: queued offline).
  static Future<bool> updateTime(
    String workoutId, {
    required DateTime startedAt,
    required DateTime completedAt,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before editing a workout.');
    final seconds = completedAt.difference(startedAt).inSeconds;
    if (seconds <= 0) throw ArgumentError('The end must be after the start.');
    final db = FirebaseFirestore.instance;
    final userReference = db.collection('users').doc(user.uid);
    final workoutReference = userReference
        .collection('workouts')
        .doc(workoutId);
    // Read from the phone's copy when offline (it was just on screen).
    final data = (await _readOrNull(workoutReference))?.data();
    final oldDay = data?['exerciseGoalDay'] as String?;
    final oldMinutes = (data?['exerciseGoalMinutes'] as num?)?.toInt() ?? 0;
    final newDay = localDayKey(completedAt);
    final newMinutes = (seconds / 60).ceil();

    final batch = db.batch()
      ..update(workoutReference, {
        'startedAt': Timestamp.fromDate(startedAt),
        'completedAt': Timestamp.fromDate(completedAt),
        'durationSeconds': seconds,
        'durationMinutes': seconds / 60,
        'exerciseGoalDay': newDay,
        'exerciseGoalMinutes': newMinutes,
      });
    void addMinutes(String day, int minutes) {
      if (minutes == 0) return;
      batch.set(
        userReference.collection('metrics_daily').doc(day),
        {
          'exercise_time': exerciseTimeIncrement(minutes),
          'date': day,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }

    if (oldDay == newDay) {
      addMinutes(newDay, newMinutes - oldMinutes);
    } else {
      if (oldDay != null) addMinutes(oldDay, -oldMinutes);
      addMinutes(newDay, newMinutes);
    }
    if (data?['shareToCircle'] == true) {
      batch.update(userReference.collection('circle_activity').doc(workoutId), {
        'minutes': newMinutes,
        'day': Timestamp.fromDate(completedAt),
      });
    }
    return syncedOrQueued(batch.commit());
  }

  /// Saves without a transaction so it works offline: personal bests are
  /// compared with the phone's copy and the write syncs later. `synced` is
  /// false when it is still waiting for a connection.
  static Future<({String id, bool synced})> save({
    required DateTime startedAt,
    required int durationSeconds,
    required List<WorkoutExerciseRecord> exercises,
    bool shareToCircle = false,
    // A workout recorded elsewhere (the Apple Watch): its own document id,
    // so saving it twice writes one workout, its real end and its name.
    String? id,
    DateTime? completedAt,
    String? customName,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw StateError('Sign in before saving a workout.');
    try {
      // A one-time migration that needs the server; never let it block a save.
      await backfillPersonalBestsOnce().timeout(const Duration(seconds: 5));
    } catch (error) {
      debugPrint('Personal best backfill skipped: $error');
    }

    completedAt ??= DateTime.now();
    final goalMinutes = durationSeconds <= 0
        ? 0
        : (durationSeconds / 60).ceil();
    final goalDay = localDayKey(completedAt);
    final db = FirebaseFirestore.instance;
    final document = db
        .collection('users')
        .doc(user.uid)
        .collection('workouts')
        .doc(id);
    final setCount = exercises.fold<int>(
      0,
      (total, exercise) => total + exercise.sets.length,
    );
    WorkoutExerciseRecord? selectedActivity;
    for (final exercise in exercises) {
      if (exercise.category == 'Cardio' || exercise.category == 'Sports') {
        selectedActivity = exercise;
        break;
      }
    }
    final activityName = selectedActivity?.name ?? 'Workout';
    final activityCategory = selectedActivity?.category;
    final activityFields = <String, dynamic>{'activityName': activityName};
    if (activityCategory != null) {
      activityFields['activityCategory'] = activityCategory;
    }
    final circleActivityFields = <String, dynamic>{
      // Friends see what was trained ("Push"), not just "Workout".
      'name':
          selectedActivity?.name ??
          strengthWorkoutName(exercises) ??
          activityName,
      ...activityFields,
    };
    if (selectedActivity?.distanceKm != null) {
      circleActivityFields['km'] = selectedActivity!.distanceKm;
    }
    final circleDocument = db
        .collection('users')
        .doc(user.uid)
        .collection('circle_activity')
        .doc(document.id);
    final dailyReference = db
        .collection('users')
        .doc(user.uid)
        .collection('metrics_daily')
        .doc(goalDay);
    final personalBestCandidates = _bestCandidatesForExerciseRecords(exercises);
    final personalBestReferences = {
      for (final normalizedName in personalBestCandidates.keys)
        normalizedName: db
            .collection('users')
            .doc(user.uid)
            .collection('exercise_personal_bests')
            .doc(Uri.encodeComponent(normalizedName)),
    };
    final latestAttemptReferences = {
      for (final normalizedName in personalBestCandidates.keys)
        normalizedName: db
            .collection('users')
            .doc(user.uid)
            .collection('exercise_latest_attempts')
            .doc(Uri.encodeComponent(normalizedName)),
    };
    final [personalBestSnapshots, latestAttemptSnapshots] = await Future.wait([
      for (final references in [
        personalBestReferences,
        latestAttemptReferences,
      ])
        Future.wait(
          references.values.map(_readOrNull),
        ).then((snapshots) => Map.fromIterables(references.keys, snapshots)),
    ]);
    final batch = db.batch();
    final exerciseMaps = exercises
        .map((exercise) => _withoutPersonalBestMetadata(exercise.toMap()))
        .toList(growable: false);
    var personalBestCount = 0;
    // PRs shown on the Circle post: only lifts that beat an earlier record,
    // so a first-ever attempt at an exercise isn't announced as one.
    final circlePersonalRecords = <Map<String, dynamic>>[];
    // Offline without the phone having a copy, the previous lift and best
    // can't be read, so this workout gets no comparison or personal best.
    // Stamp the account so the next online start rebuilds them from history.
    final lookupsMissing = personalBestCandidates.keys.any(
      (name) =>
          personalBestSnapshots[name] == null ||
          latestAttemptSnapshots[name] == null,
    );
    if (lookupsMissing) {
      batch.set(db.collection('users').doc(user.uid), {
        'personalBestsStaleAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      _personalBestBackfill = null;
    }

    for (final entry in personalBestCandidates.entries) {
      final candidate = entry.value;
      final previousAttemptData = latestAttemptSnapshots[entry.key]?.data();
      final previousAttemptEstimate =
          (previousAttemptData?['estimatedOneRepMax'] as num?)?.toDouble();
      final exerciseMap = exerciseMaps[candidate.exerciseIndex];
      _addExerciseAttemptMetadata(
        exerciseMap,
        candidate.performance,
        previousPerformance: previousAttemptEstimate == null
            ? null
            : PersonalBestPerformance(
                weightLbs:
                    (previousAttemptData?['weightLbs'] as num?)?.toDouble() ??
                    0,
                reps: (previousAttemptData?['reps'] as num?)?.toInt() ?? 0,
                estimatedOneRepMax: previousAttemptEstimate,
              ),
      );
      batch.set(latestAttemptReferences[entry.key]!, {
        'exerciseName': candidate.exerciseName,
        'normalizedName': entry.key,
        'estimatedOneRepMax': candidate.performance.estimatedOneRepMax,
        'weightLbs': candidate.performance.weightLbs,
        'reps': candidate.performance.reps,
        'workoutId': document.id,
        'completedAt': Timestamp.fromDate(completedAt),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      // Supersets are compared with earlier supersets but never count as
      // personal bests.
      if (isSupersetComparisonKey(entry.key)) continue;
      final previousSnapshot = personalBestSnapshots[entry.key];
      // Offline with no copy of the old best: don't claim one, or a weaker
      // lift could overwrite it.
      if (previousSnapshot == null) continue;
      final previousData = previousSnapshot.data();
      final previousEstimate = (previousData?['estimatedOneRepMax'] as num?)
          ?.toDouble();
      final isPersonalBest = isNewPersonalBest(
        candidateEstimatedOneRepMax: candidate.performance.estimatedOneRepMax,
        previousEstimatedOneRepMax: previousEstimate,
      );
      if (!isPersonalBest) continue;
      personalBestCount++;
      if (previousEstimate != null) {
        circlePersonalRecords.add({
          'name': candidate.exerciseName,
          'weightLbs': candidate.performance.weightLbs,
          'reps': candidate.performance.reps,
          'previousWeightLbs': ?(previousData?['weightLbs'] as num?)
              ?.toDouble(),
          'previousReps': ?(previousData?['reps'] as num?)?.toInt(),
        });
      }
      exerciseMap['personalBest'] = true;
      _addPersonalBestMetadata(
        exerciseMap,
        candidate.performance,
        previousEstimatedOneRepMax: previousEstimate,
      );
      batch.set(personalBestReferences[entry.key]!, {
        'exerciseName': candidate.exerciseName,
        'normalizedName': entry.key,
        'estimatedOneRepMax': candidate.performance.estimatedOneRepMax,
        'weightLbs': candidate.performance.weightLbs,
        'reps': candidate.performance.reps,
        'workoutId': document.id,
        'achievedAt': Timestamp.fromDate(completedAt),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    }

    batch.set(document, {
      'startedAt': Timestamp.fromDate(startedAt),
      'completedAt': Timestamp.fromDate(completedAt),
      'durationSeconds': durationSeconds,
      'durationMinutes': durationSeconds / 60,
      'exerciseGoalDay': goalDay,
      'exerciseGoalMinutes': goalMinutes,
      'shareToCircle': shareToCircle,
      ...activityFields,
      'exerciseCount': exercises.length,
      'setCount': setCount,
      'exercises': exerciseMaps,
      'personalBestCount': personalBestCount,
      'personalBestVersion': 3,
      'exerciseComparisonVersion': 2,
      if (customName != null && customName.trim().isNotEmpty)
        'customName': customName.trim(),
      'createdAt': FieldValue.serverTimestamp(),
    });
    if (shareToCircle) {
      batch.set(circleDocument, {
        ...circleActivityFields,
        'minutes': goalMinutes,
        'day': Timestamp.fromDate(completedAt),
        'sets': setCount,
        'kind': 'workout',
        if (circlePersonalRecords.isNotEmpty)
          'personalRecords': circlePersonalRecords,
        'exercises': [
          for (final exercise in exercises)
            if (exercise.sets.isNotEmpty) _circleExerciseSummary(exercise),
        ],
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    batch.set(dailyReference, {
      'exercise_time': exerciseTimeIncrement(goalMinutes),
      'date': goalDay,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    return (id: document.id, synced: await syncedOrQueued(batch.commit()));
  }
}

/// What a Circle post shows for one exercise: its set count and best set
/// (heaviest by estimated max; most reps when it's bodyweight).
Map<String, dynamic> _circleExerciseSummary(WorkoutExerciseRecord exercise) {
  final best = bestPersonalBestPerformance(
    exercise.sets.map((set) => (weightLbs: set.weightLbs, reps: set.reps)),
  );
  final mostReps = exercise.sets.fold<int>(
    0,
    (most, set) => set.reps > most ? set.reps : most,
  );
  return {
    'name': exercise.name,
    'sets': exercise.sets.length,
    if (best != null) 'bestWeightLbs': best.weightLbs,
    'bestReps': best?.reps ?? mostReps,
  };
}

/// The key an exercise's last attempt and personal best are kept under: its
/// name, marked when it was done in a superset (it has a superset partner
/// saved after it, or is one), so a superset is only compared with earlier
/// supersets. [names] and [supersetWith] are the workout's exercises.
String exerciseComparisonKey(
  List<String> names,
  List<String?> supersetWith,
  int index,
) {
  final normalized = normalizeExerciseName(names[index]);
  final superset =
      supersetWith[index] != null ||
      (index + 1 < names.length && supersetWith[index + 1] == names[index]);
  return superset && normalized.isNotEmpty
      ? '$normalized$_supersetKeySuffix'
      : normalized;
}

const _supersetKeySuffix = ' (superset)';

/// Whether [key] (from [exerciseComparisonKey]) is for a superset.
bool isSupersetComparisonKey(String key) => key.endsWith(_supersetKeySuffix);

Map<String, _PersonalBestCandidate> _bestCandidatesForExerciseRecords(
  List<WorkoutExerciseRecord> exercises,
) {
  final candidates = <String, _PersonalBestCandidate>{};
  final names = [for (final e in exercises) e.name];
  final supersetWith = [for (final e in exercises) e.supersetWith];
  for (var index = 0; index < exercises.length; index++) {
    final exercise = exercises[index];
    final normalizedName = exerciseComparisonKey(names, supersetWith, index);
    if (normalizedName.isEmpty) continue;
    final performance = bestPersonalBestPerformance(
      exercise.sets.map((set) => (weightLbs: set.weightLbs, reps: set.reps)),
    );
    if (performance == null) continue;
    final existing = candidates[normalizedName];
    if (existing == null ||
        performance.estimatedOneRepMax >
            existing.performance.estimatedOneRepMax) {
      candidates[normalizedName] = _PersonalBestCandidate(
        exerciseIndex: index,
        exerciseName: exercise.name.trim(),
        performance: performance,
      );
    }
  }
  return candidates;
}

Map<String, _PersonalBestCandidate> _bestCandidatesForRawExercises(
  List<Map<String, dynamic>> exercises,
) {
  final candidates = <String, _PersonalBestCandidate>{};
  final names = [for (final e in exercises) e['name'] as String? ?? ''];
  final supersetWith = [
    for (final e in exercises) e['supersetWith'] as String?,
  ];
  for (var index = 0; index < exercises.length; index++) {
    final exercise = exercises[index];
    final exerciseName = names[index].trim();
    final normalizedName = exerciseComparisonKey(names, supersetWith, index);
    if (normalizedName.isEmpty) continue;
    final rawSets = exercise['sets'] as List? ?? const [];
    final performance = bestPersonalBestPerformance(
      rawSets.whereType<Map>().map(
        (set) => (
          weightLbs: (set['weightLbs'] as num?)?.toDouble() ?? 0,
          reps: (set['reps'] as num?)?.toInt() ?? 0,
        ),
      ),
    );
    if (performance == null) continue;
    final existing = candidates[normalizedName];
    if (existing == null ||
        performance.estimatedOneRepMax >
            existing.performance.estimatedOneRepMax) {
      candidates[normalizedName] = _PersonalBestCandidate(
        exerciseIndex: index,
        exerciseName: exerciseName,
        performance: performance,
      );
    }
  }
  return candidates;
}

Map<String, dynamic> _withoutPersonalBestMetadata(
  Map<String, dynamic> exercise,
) {
  final cleaned = Map<String, dynamic>.from(exercise);
  cleaned.remove('personalBest');
  cleaned.remove('personalBestEstimatedOneRepMax');
  cleaned.remove('previousBestEstimatedOneRepMax');
  cleaned.remove('personalBestWeightLbs');
  cleaned.remove('personalBestReps');
  cleaned.remove('currentAttemptEstimatedOneRepMax');
  cleaned.remove('previousAttemptEstimatedOneRepMax');
  cleaned.remove('currentAttemptWeightLbs');
  cleaned.remove('previousAttemptWeightLbs');
  cleaned.remove('currentAttemptReps');
  cleaned.remove('previousAttemptReps');
  cleaned.remove('attemptChangePercent');
  cleaned.remove('attemptTrend');
  return cleaned;
}

void _addPersonalBestMetadata(
  Map<String, dynamic> exercise,
  PersonalBestPerformance performance, {
  double? previousEstimatedOneRepMax,
}) {
  exercise['personalBestEstimatedOneRepMax'] = performance.estimatedOneRepMax;
  exercise['personalBestWeightLbs'] = performance.weightLbs;
  exercise['personalBestReps'] = performance.reps;
  if (previousEstimatedOneRepMax != null) {
    exercise['previousBestEstimatedOneRepMax'] = previousEstimatedOneRepMax;
  }
}

void _addExerciseAttemptMetadata(
  Map<String, dynamic> exercise,
  PersonalBestPerformance performance, {
  PersonalBestPerformance? previousPerformance,
}) {
  exercise['currentAttemptEstimatedOneRepMax'] = performance.estimatedOneRepMax;
  exercise['currentAttemptWeightLbs'] = performance.weightLbs;
  exercise['currentAttemptReps'] = performance.reps;
  if (previousPerformance == null) return;
  final changePercent = exercisePerformanceChangePercent(
    currentEstimatedOneRepMax: performance.estimatedOneRepMax,
    previousEstimatedOneRepMax: previousPerformance.estimatedOneRepMax,
  );
  exercise['previousAttemptEstimatedOneRepMax'] =
      previousPerformance.estimatedOneRepMax;
  exercise['previousAttemptWeightLbs'] = previousPerformance.weightLbs;
  exercise['previousAttemptReps'] = previousPerformance.reps;
  exercise['attemptChangePercent'] = changePercent;
  exercise['attemptTrend'] = exerciseAttemptTrend(changePercent).name;
}

ExerciseAttemptTrend? _parseExerciseAttemptTrend(String? value) =>
    switch (value) {
      'improved' => ExerciseAttemptTrend.improved,
      'maintained' => ExerciseAttemptTrend.maintained,
      'declined' => ExerciseAttemptTrend.declined,
      _ => null,
    };

class _PersonalBestCandidate {
  const _PersonalBestCandidate({
    required this.exerciseIndex,
    required this.exerciseName,
    required this.performance,
  });

  final int exerciseIndex;
  final String exerciseName;
  final PersonalBestPerformance performance;
}

class _StoredPersonalBest {
  const _StoredPersonalBest({
    required this.exerciseName,
    required this.normalizedName,
    required this.performance,
    required this.workoutId,
    required this.achievedAt,
  });

  final String exerciseName;
  final String normalizedName;
  final PersonalBestPerformance performance;
  final String workoutId;
  final DateTime achievedAt;

  Map<String, dynamic> toMap() => {
    'exerciseName': exerciseName,
    'normalizedName': normalizedName,
    'estimatedOneRepMax': performance.estimatedOneRepMax,
    'weightLbs': performance.weightLbs,
    'reps': performance.reps,
    'workoutId': workoutId,
    'achievedAt': Timestamp.fromDate(achievedAt),
    'updatedAt': FieldValue.serverTimestamp(),
  };
}

class _StoredExerciseAttempt {
  const _StoredExerciseAttempt({
    required this.exerciseName,
    required this.normalizedName,
    required this.performance,
    required this.workoutId,
    required this.completedAt,
  });

  final String exerciseName;
  final String normalizedName;
  final PersonalBestPerformance performance;
  final String workoutId;
  final DateTime completedAt;

  Map<String, dynamic> toMap() => {
    'exerciseName': exerciseName,
    'normalizedName': normalizedName,
    'estimatedOneRepMax': performance.estimatedOneRepMax,
    'weightLbs': performance.weightLbs,
    'reps': performance.reps,
    'workoutId': workoutId,
    'completedAt': Timestamp.fromDate(completedAt),
    'updatedAt': FieldValue.serverTimestamp(),
  };
}

class _PersonalBestWorkoutUpdate {
  const _PersonalBestWorkoutUpdate({
    required this.reference,
    required this.exercises,
    required this.personalBestCount,
  });

  final DocumentReference<Map<String, dynamic>> reference;
  final List<Map<String, dynamic>> exercises;
  final int personalBestCount;
}
