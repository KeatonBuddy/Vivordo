import 'dart:async';

import '../utils/performance_trace.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:health/health.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import 'package:vivordo_health/src/utils/exercise_minutes.dart';
import 'day_record_service.dart';
import 'stress_score_service.dart';
import '../utils/merge_write.dart';
import '../utils/metric_cleanup.dart';
import '../utils/step_totals.dart';
import '../utils/sleep_stage_aggregation.dart';
import '../utils/foreground_transaction.dart';

// ─── Metric definitions ──────────────────────────────────────────────────────

/// Every HealthKit metric the app supports, with UI metadata.
class HealthMetricDef {
  final String key; // Firestore metricType value
  final HealthDataType type; // HealthKit data type
  final String label; // Display label
  final String description; // One-line description for consent UI
  const HealthMetricDef({
    required this.key,
    required this.type,
    required this.label,
    required this.description,
  });

  /// The type to request on this platform; null when Health Connect has no
  /// equivalent (the metric is then hidden on Android).
  HealthDataType? get platformType =>
      defaultTargetPlatform == TargetPlatform.android &&
          _androidTypeOverrides.containsKey(key)
      ? _androidTypeOverrides[key]
      : type;
}

// HealthKit types Health Connect lacks; null = no equivalent.
// shortcut: Android HRV is RMSSD, not SDNN; stress thresholds were tuned on SDNN, recalibrate if Android stress scores look off.
const Map<String, HealthDataType?> _androidTypeOverrides = {
  'distance': HealthDataType.DISTANCE_DELTA,
  'hrv': HealthDataType.HEART_RATE_VARIABILITY_RMSSD,
  'exercise_time': null,
};

/// Metrics readable on the current platform.
List<HealthMetricDef> get kAvailableHealthMetrics =>
    kHealthMetrics.where((m) => m.platformType != null).toList();

/// Full list of HealthKit metrics the app can read.
/// The only requirement to activate these is purchasing the HealthKit
/// capability in your Apple Developer account and adding a real device.
/// The code is complete — no further changes needed once HealthKit is bought.
const List<HealthMetricDef> kHealthMetrics = [
  // ── Activity ────────────────────────────────────────────────────────────────
  HealthMetricDef(
    key: 'steps',
    type: HealthDataType.STEPS,
    label: 'Steps',
    description: 'Daily step count from your iPhone or Apple Watch',
  ),
  HealthMetricDef(
    key: 'active_calories',
    type: HealthDataType.ACTIVE_ENERGY_BURNED,
    label: 'Active Calories',
    description: 'Calories burned during active movement',
  ),
  HealthMetricDef(
    key: 'exercise_time',
    type: HealthDataType.EXERCISE_TIME,
    label: 'Exercise Time',
    description: 'Minutes of exercise recorded by Apple Watch',
  ),
  HealthMetricDef(
    key: 'distance',
    type: HealthDataType.DISTANCE_WALKING_RUNNING,
    label: 'Distance',
    description: 'Distance walked or run',
  ),
  // ── Heart ───────────────────────────────────────────────────────────────────
  HealthMetricDef(
    key: 'heart_rate',
    type: HealthDataType.HEART_RATE,
    label: 'Heart Rate',
    description: 'Resting and active heart rate readings (bpm)',
  ),
  HealthMetricDef(
    key: 'resting_heart_rate',
    type: HealthDataType.RESTING_HEART_RATE,
    label: 'Resting Heart Rate',
    description: 'Your daily resting heart rate (bpm)',
  ),
  HealthMetricDef(
    key: 'hrv',
    type: HealthDataType.HEART_RATE_VARIABILITY_SDNN,
    label: 'HRV',
    description: 'Heart Rate Variability — used to estimate your stress level',
  ),
  // ── Breathing / Vitals ──────────────────────────────────────────────────────
  HealthMetricDef(
    key: 'blood_oxygen',
    type: HealthDataType.BLOOD_OXYGEN,
    label: 'Blood Oxygen',
    description: 'SpO₂ readings from Apple Watch',
  ),
  HealthMetricDef(
    key: 'respiratory_rate',
    type: HealthDataType.RESPIRATORY_RATE,
    label: 'Respiratory Rate',
    description: 'Breaths per minute — elevated rates signal stress or illness',
  ),
  // ── Sleep ───────────────────────────────────────────────────────────────────
  HealthMetricDef(
    key: 'sleep',
    type: HealthDataType.SLEEP_ASLEEP,
    label: 'Sleep',
    description: 'Sleep duration tracked by Apple Watch or iPhone',
  ),
  // ── Body ────────────────────────────────────────────────────────────────────
  HealthMetricDef(
    key: 'weight',
    type: HealthDataType.WEIGHT,
    label: 'Weight',
    description: 'Body weight logged manually or via smart scale',
  ),
  HealthMetricDef(
    key: 'body_fat',
    type: HealthDataType.BODY_FAT_PERCENTAGE,
    label: 'Body Fat %',
    description: 'Body fat percentage from compatible devices',
  ),
  // ── Fitness ─────────────────────────────────────────────────────────────────
  // TODO: uncomment once HealthDataType.VO2MAX is confirmed available in this
  // version of the health package. Gave 'undefined_enum_constant' on 12.2.1 —
  // may need a newer package version or Apple Developer HealthKit capability.
  // HealthMetricDef(
  //   key: 'vo2max',
  //   type: HealthDataType.VO2MAX,
  //   label: 'VO₂ Max',
  //   description: 'Cardio fitness score from Apple Watch workouts',
  // ),
];

/// Convenience lookup: metricKey → HealthMetricDef
final Map<String, HealthMetricDef> kMetricByKey = {
  for (final m in kHealthMetrics) m.key: m,
};

/// Apple calls its light-sleep stage "Core". The health package exposes that
/// category as SLEEP_LIGHT, so it is mapped back to the Apple-facing name when
/// written to Firestore.
const List<HealthDataType> kSleepStageTypes = [
  HealthDataType.SLEEP_AWAKE,
  HealthDataType.SLEEP_LIGHT,
  HealthDataType.SLEEP_DEEP,
  HealthDataType.SLEEP_REM,
];

// ─── HealthService ───────────────────────────────────────────────────────────

class HealthService {
  static final HealthService _instance = HealthService._internal();
  factory HealthService() => _instance;
  HealthService._internal();

  final Health _health = Health();
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  bool _isRequestingAuthorization = false;
  Future<bool>? _authorizationFuture;
  bool? _authorizationResultThisSession;
  Future<void>? _activeSync;
  int _pendingSyncDays = 0;
  int _runningSyncDays = 0;
  bool _whoopConnected = false;
  bool _fitbitConnected = false;

  Future<void> _refreshWearableConnections(String uid) async {
    final user = await _db.collection('users').doc(uid).get();
    final data = user.data();
    _whoopConnected = data?['whoopConnected'] == true;
    _fitbitConnected = data?['fitbitConnected'] == true;
  }

  // Apple Health is the fallback for metrics supplied directly by a connected
  // wearable. Steps are intentionally handled separately as Apple
  // Health-only data.
  bool _connectedWearableHasPriority(Map<String, dynamic>? day, String key) {
    final metric = day?[key] as Map?;
    final source = metric?['source'];
    if (key == 'heart_rate' && source == 'whoop_ble') {
      final raw = metric?['lastReadingAt'];
      final lastReadingAt = raw is Timestamp ? raw.toDate() : null;
      return _whoopConnected &&
          lastReadingAt != null &&
          DateTime.now().difference(lastReadingAt) <=
              const Duration(minutes: 5);
    }
    return (source == 'whoop' && _whoopConnected && key != 'heart_rate') ||
        (source == 'fitbit' && _fitbitConnected);
  }

  List<HealthDataType> get _authorizationTypes => [
    ...kAvailableHealthMetrics.map((metric) => metric.platformType!),
    ...kSleepStageTypes,
    ..._inBedTypes,
  ];

  /// Time in bed (iOS only), the fallback for nights without a wearable.
  List<HealthDataType> get _inBedTypes => [
    if (_health.isDataTypeAvailable(HealthDataType.SLEEP_IN_BED))
      HealthDataType.SLEEP_IN_BED,
  ];

  List<HealthDataAccess> get _authorizationAccess => List.filled(
    _authorizationTypes.length,
    HealthDataAccess.READ,
    growable: false,
  );

  // ─── Sync preferences (shared broadcast) ─────────────────────────────────

  // All callers share ONE Firestore listener via a broadcast stream.
  // Multiple listeners on the same doc caused Firestore's internal assertion error.
  Stream<Map<String, bool>>? _consentBroadcast;
  String? _consentCacheUid;

  Stream<Map<String, bool>> consentStream() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return Stream.value({});
    if (_consentBroadcast != null && _consentCacheUid == uid) {
      return _consentBroadcast!;
    }
    _consentCacheUid = uid;
    _consentBroadcast = _db.collection('users').doc(uid).snapshots().map((
      snap,
    ) {
      final raw = snap.data()?['healthKitConsent'] as Map? ?? {};
      return raw.map((k, v) => MapEntry(k.toString(), v == true));
    }).asBroadcastStream();
    return _consentBroadcast!;
  }

  /// Clear cached stream on sign-out so the next user gets a fresh listener.
  void clearConsentCache() {
    _consentBroadcast = null;
    _consentCacheUid = null;
  }

  /// Read the user's metric sync selections once (non-reactive).
  Future<Map<String, bool>> getConsent() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return {};
    final doc = await _db.collection('users').doc(uid).get();
    final raw = doc.data()?['healthKitConsent'] as Map? ?? {};
    return raw.map((k, v) => MapEntry(k.toString(), v == true));
  }

  // ─── Permission requests ───────────────────────────────────────────────────

  /// Ensures all HealthKit read permissions used by routine sync are resolved.
  ///
  /// HealthKit deliberately reports read authorization as undetermined on iOS.
  /// Once this process has completed a request, an undetermined re-check means
  /// reads may be attempted; individual denied types will simply return no data.
  Future<bool> ensureHealthAuthorization() {
    final activeRequest = _authorizationFuture;
    if (activeRequest != null) {
      debugPrint(
        '[HealthService] Duplicate authorization request reused '
        '(requesting: $_isRequestingAuthorization).',
      );
      return activeRequest;
    }

    _isRequestingAuthorization = true;
    final request = _requestAndVerifyAuthorization();
    _authorizationFuture = request;
    return request.whenComplete(() {
      if (identical(_authorizationFuture, request)) {
        _authorizationFuture = null;
        _isRequestingAuthorization = false;
      }
    });
  }

  Future<bool> _requestAndVerifyAuthorization() async {
    final types = _authorizationTypes;
    final access = _authorizationAccess;

    try {
      await _health.configure();
      debugPrint('[HealthService] Authorization check started.');
      final current = await _health.hasPermissions(types, permissions: access);
      if (current == true) return true;

      // A READ check is always null on iOS. Do not reopen the sheet after a
      // request already completed during this app session.
      final previousResult = _authorizationResultThisSession;
      if (current == null && previousResult != null) {
        return previousResult;
      }

      debugPrint('[HealthService] Authorization request started.');
      final requested = await _health.requestAuthorization(
        types,
        permissions: access,
      );
      _authorizationResultThisSession = requested;
      debugPrint('[HealthService] Authorization request result: $requested.');
      return requested;
    } catch (error) {
      _authorizationResultThisSession = false;
      debugPrint('[HealthService] Authorization unavailable: $error');
      return false;
    }
  }

  /// Request HealthKit permission for ALL metrics at once, then do a full sync.
  /// Call this when the user taps "Connect Apple Health" for the first time.
  Future<bool> enableAll() async {
    final granted = await ensureHealthAuthorization();

    if (!granted) return false;

    // Mark all as requested/consented. On iOS, HealthKit does not disclose
    // per-type read grants after the prompt, so this records the user's app
    // intent while the actual charts still depend on real HealthKit data reads.
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return granted;
    final consentMap = {for (final m in kAvailableHealthMetrics) m.key: true};
    await _db.collection('users').doc(uid).set({
      'healthKitConsent': consentMap,
    }, SetOptions(merge: true));

    // The last 30 days, or the first time on this account the history
    // import, which can take a few minutes, so it isn't waited for.
    unawaited(syncWithHistory());
    return granted;
  }

  /// Days of Health history imported once per account (docs/scores.md §4).
  static const historyDays = 90;

  /// Where the running history import is, for onboarding's "Getting to know
  /// you": `health`, `calendar`, `scoring` or `done`; null before one runs.
  static final historyStep = ValueNotifier<String?>(null);
  static Future<void>? _historyQueue;

  /// The sign-in and first-connect sync: the last 30 days, or once per
  /// account the history import: [historyDays] of Health and
  /// [DayRecordService.historyDays] of calendar day records, each as soon
  /// as it's connected. The server then scores the imported days in order
  /// (functions/history_import.js), so the usuals exist on day one. A part
  /// is marked done only once it's scored; an unfinished one runs again.
  /// A calendar that came back empty or failed is retried once a day (see
  /// [calendarHistoryDue]), and with nothing recorded nothing is rescored.
  /// Calls queue behind each other, so onboarding's call after the calendar
  /// connects picks up what the earlier one (from Health) couldn't.
  /// [recent] off skips the usual 30-day sync when there's no Health to
  /// import, so onboarding only waits for what's new. The calendar is read
  /// only after onboarding, or from its last step ([calendar]), once the
  /// calendar and AI consent steps are done: rated without consent, four
  /// weeks of events would stay rated by the rules alone.
  Future<void> syncWithHistory({bool recent = true, bool calendar = false}) {
    final run = (_historyQueue ?? Future<void>.value())
        .catchError((Object _) {})
        .then((_) => _syncWithHistory(recent, calendar));
    _historyQueue = run;
    return run.whenComplete(() {
      if (identical(_historyQueue, run)) _historyQueue = null;
    });
  }

  Future<void> _syncWithHistory(bool recent, bool allowCalendar) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final user = _db.collection('users').doc(uid);
    final consent = await getConsent();
    final data = (await user.get()).data();
    final run = data?['historyImport'];
    // The first imports were Health only and marked just `state: done`.
    final healthDone =
        run is Map &&
        (run['health'] == 'done' ||
            (run['health'] == null && run['state'] == 'done'));
    final importHealth = !healthDone && consent.containsValue(true);
    final today = localDayKey(DateTime.now());
    final importCalendar =
        calendarHistoryDue(
          run,
          explicit: allowCalendar,
          onboarded: data?['onboardingCompleted'] == true,
          today: today,
        ) &&
        await DayRecordService.calendarConnected();
    if (!importHealth && !importCalendar) {
      if (recent) await syncToFirestore(daysBack: 30);
      return;
    }
    // Marked only once something will be imported: while it's running the
    // server leaves old days to rebuildHistory, which then rescores them all.
    var running = false;
    Future<void> markRunning() async {
      running = true;
      await user.set({
        'historyImport': {
          'state': 'running',
          'startedAt': FieldValue.serverTimestamp(),
        },
      }, SetOptions(merge: true));
    }

    if (importHealth) {
      await markRunning();
      historyStep.value = 'health';
      await syncToFirestore(daysBack: historyDays);
    }
    var calendar = false;
    if (importCalendar) {
      historyStep.value = 'calendar';
      try {
        calendar = await DayRecordService.syncHistory(
          beforeWrite: running ? null : markRunning,
        );
      } catch (error) {
        debugPrint('HealthService: calendar history failed: $error');
      }
      if (!calendar) {
        await user.set({
          'historyImport': {'calendarTriedOn': today},
        }, SetOptions(merge: true));
      }
    }
    if (!running) {
      // The calendar had nothing to record: just the usual sync.
      if (recent) await syncToFirestore(daysBack: 30);
      historyStep.value = 'done';
      return;
    }
    if (!importHealth && recent) await syncToFirestore(daysBack: 30);
    if (FirebaseAuth.instance.currentUser?.uid != uid) return;
    historyStep.value = 'scoring';
    try {
      await FirebaseFunctions.instance
          .httpsCallable(
            'rebuildHistory',
            options: HttpsCallableOptions(timeout: const Duration(minutes: 9)),
          )
          .call<void>();
      await user.set({
        'historyImport': {
          if (importHealth) 'health': 'done',
          if (calendar) 'calendar': 'done',
        },
      }, SetOptions(merge: true));
    } catch (error) {
      debugPrint(
        'HealthService: history rebuild failed, retried later: $error',
      );
    }
    historyStep.value = 'done';
  }

  /// Whether to read the calendar's history now: until it's recorded, when
  /// onboarding asks ([explicit]), or after onboarding at most once a day,
  /// so an empty or unreadable calendar isn't fetched on every launch.
  @visibleForTesting
  static bool calendarHistoryDue(
    Object? run, {
    required bool explicit,
    required bool onboarded,
    required String today,
  }) {
    if (run is Map && run['calendar'] == 'done') return false;
    if (explicit) return true;
    return onboarded && !(run is Map && run['calendarTriedOn'] == today);
  }

  /// Request HealthKit permission for a single metric, then sync it.
  Future<bool> enableMetric(String metricKey) async {
    final def = kMetricByKey[metricKey];
    if (def == null) return false;

    // Use the same complete type/access lists as routine sync authorization.
    // iOS presents permissions once while Firestore consent controls which
    // metrics Vivordo actually reads and stores.
    final granted = await ensureHealthAuthorization();

    await _setConsent(metricKey, granted);
    if (granted) {
      await syncMetric(metricKey, daysBack: 30);
    }
    return granted;
  }

  /// Revoke consent for a metric and remove its data from every daily doc.
  Future<void> disableMetric(String metricKey) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    await _setConsent(metricKey, false);

    final query = await _db
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .get();
    if (query.docs.isEmpty) return;

    // Firestore batches are capped at 500 ops — chunk to stay under the limit.
    const chunkSize = 400;
    for (int i = 0; i < query.docs.length; i += chunkSize) {
      final chunk = query.docs.sublist(
        i,
        (i + chunkSize).clamp(0, query.docs.length),
      );
      final batch = _db.batch();
      for (final doc in chunk) {
        batch.update(doc.reference, {metricKey: FieldValue.delete()});
      }
      await batch.commit();
    }
  }

  /// Revoke ALL metrics and delete all HealthKit data from Firestore.
  Future<void> disableAll() async {
    for (final m in kHealthMetrics) {
      await disableMetric(m.key);
    }
  }

  // ─── Sync ──────────────────────────────────────────────────────────────────

  Future<void> syncMetric(String metricKey, {int daysBack = 30}) async {
    final authorized = await ensureHealthAuthorization();
    if (!authorized) {
      debugPrint(
        '[HealthService] Health authorization unavailable; skipping sync.',
      );
      return;
    }
    await _syncMetric(metricKey, daysBack: daysBack);
  }

  /// Syncs one metric. Inside a full sync ([into]) its writes join the
  /// sync's single commit; on its own it reads its days and commits itself.
  Future<void> _syncMetric(
    String metricKey, {
    int daysBack = 30,
    bool refreshWearableConnections = true,
    _SyncWrites? into,
  }) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    if (refreshWearableConnections) await _refreshWearableConnections(uid);
    final def = kMetricByKey[metricKey];
    if (def == null || def.platformType == null) return;
    // Heart-rate samples are the heavy part, and only big days and the
    // sleeping heart rate use them: 30 days, even in a history import.
    if (metricKey == 'heart_rate' && daysBack > 30) daysBack = 30;

    await _health.configure();

    // HealthKit intentionally does not reveal read authorization status on iOS.
    // Only explicit user actions request permission; routine syncs read the
    // selected metrics and let HealthKit return the data available to the app.

    final writes =
        into?.metric() ?? await _SyncWrites.read(_db, uid, daysBack: daysBack);
    await _stageMetric(uid, metricKey, def, daysBack, writes);
    if (into != null) {
      into.add(writes);
    } else {
      await _commit(uid, writes);
    }
  }

  Future<void> _commit(String uid, _SyncWrites writes) async {
    await writes.commit(_db);
    await _promoteAppleHeartRateIfBleStale(uid, writes.heartRates);
    debugPrint('HealthService: committed ${writes.length} changed write(s).');
  }

  Future<void> _stageMetric(
    String uid,
    String metricKey,
    HealthMetricDef def,
    int daysBack,
    _SyncWrites writes,
  ) async {
    if (metricKey == 'steps') {
      await _syncStepTotals(uid, writes, daysBack: daysBack);
      return;
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = today.subtract(Duration(days: daysBack - 1));

    try {
      if (metricKey == 'sleep') {
        await _syncSleep(uid, writes, start: start, end: now);
        return;
      }

      if (_usesDailyTotals(def.type)) {
        // Active calories come in hourly totals so each day also keeps
        // byHour (the detail screen's "usual for this time of day"). The
        // day's sum is the same either way.
        final hourly = def.type == HealthDataType.ACTIVE_ENERGY_BURNED;
        final dataPoints = await _health.getHealthIntervalDataFromTypes(
          startDate: start,
          endDate: now,
          types: [def.platformType!],
          interval: hourly
              ? const Duration(hours: 1).inSeconds
              : const Duration(days: 1).inSeconds,
        );

        if (dataPoints.isEmpty) {
          debugPrint(
            'HealthService.syncMetric($metricKey): no daily total data returned from Apple Health.',
          );
          await _deleteMetricForMissingDays(
            uid,
            writes,
            metricKey,
            start: start,
            end: now,
            daysWithData: const {},
          );
          return;
        }

        final daysWithData = await _writeDataPoints(
          uid,
          writes,
          def,
          dataPoints,
        );
        await _deleteMetricForMissingDays(
          uid,
          writes,
          metricKey,
          start: start,
          end: now,
          daysWithData: daysWithData,
        );
        return;
      }

      final dataPoints = await _health.getHealthDataFromTypes(
        startTime: start,
        endTime: now,
        types: [def.platformType!],
      );

      if (metricKey == 'steps') {
        debugPrint(
          'DEBUG STEPS: Apple Health returned ${dataPoints.length} step data point(s) for $daysBack day(s).',
        );
      }

      if (dataPoints.isEmpty) {
        if (metricKey == 'steps') {
          debugPrint(
            'DEBUG STEPS: No step data returned from Apple Health. Nothing will be written to Firebase.',
          );
        }
        await _deleteMetricForMissingDays(
          uid,
          writes,
          metricKey,
          start: start,
          end: now,
          daysWithData: const {},
        );
        return;
      }

      final daysWithData = await _writeDataPoints(uid, writes, def, dataPoints);
      await _deleteMetricForMissingDays(
        uid,
        writes,
        metricKey,
        start: start,
        end: now,
        daysWithData: daysWithData,
      );
    } catch (e, st) {
      debugPrint('HealthService.syncMetric($metricKey): $e\n$st');
      rethrow; // Surface Firestore/permissions errors to the caller
    }
  }

  Future<List<SleepInterval>> _sleepIntervals(
    DateTime start,
    DateTime end,
  ) async {
    final points = await _health.getHealthDataFromTypes(
      startTime: start.subtract(const Duration(hours: 12)),
      endTime: end,
      types: [HealthDataType.SLEEP_ASLEEP, ...kSleepStageTypes, ..._inBedTypes],
    );
    return [
      for (final point in _health.removeDuplicates(points))
        if (_sleepStageForType(point.type) case final stage?
            when point.dateTo.isAfter(point.dateFrom))
          SleepInterval(stage: stage, start: point.dateFrom, end: point.dateTo),
    ];
  }

  /// The last [days] nights (bed to wake) straight from Apple Health or
  /// Health Connect, for prefilling the usual sleep schedule in onboarding,
  /// before the first sync has reached Firestore.
  Future<List<({DateTime start, DateTime end, double? asleepHours})>>
  recentSleepNights({int days = 14}) async {
    final end = DateTime.now();
    final intervals = await _sleepIntervals(
      end.subtract(Duration(days: days)),
      end,
    );
    return [
      for (final summary in summarizeSleepByWakeDay(intervals))
        (
          start: summary.bedtime,
          end: summary.wakeTime,
          asleepHours: summary.totalAsleepMinutes / 60,
        ),
    ];
  }

  Future<void> _syncSleep(
    String uid,
    _SyncWrites writes, {
    required DateTime start,
    required DateTime end,
  }) async {
    final intervals = await _sleepIntervals(start, end);

    final summaries = summarizeSleepByWakeDay(intervals).where((summary) {
      return !summary.date.isBefore(
            DateTime(start.year, start.month, start.day),
          ) &&
          !summary.date.isAfter(DateTime(end.year, end.month, end.day));
    }).toList();
    final daysWithData = <String>{};

    if (summaries.isNotEmpty) {
      for (final summary in summaries) {
        final day = localDayKey(summary.date);
        daysWithData.add(day);
        final hours = summary.totalAsleepMinutes / 60;
        final entries = summary.asleepIntervals
            .map(
              (interval) => {
                'start': Timestamp.fromDate(interval.start),
                'end': Timestamp.fromDate(interval.end),
                'minutes':
                    interval.end.difference(interval.start).inMilliseconds /
                    60000,
              },
            )
            .toList(growable: false);
        final ref = _db
            .collection('users')
            .doc(uid)
            .collection('metrics_daily')
            .doc(day);
        if (_connectedWearableHasPriority(await writes.day(ref), 'sleep')) {
          continue;
        }
        // One night at a time: 90 days of watch heart rate in one read would
        // be over 100,000 samples.
        final sleepingHr = sleepingHeartRate(
          summary,
          await _sleepHeartRateReadings(summary.bedtime, summary.wakeTime),
        );
        await writes.set(ref, {
          'sleeping_heart_rate': sleepingHr == null
              ? FieldValue.delete()
              : {'avg': sleepingHr, 'unit': 'bpm', 'source': 'apple_health'},
          'sleep': {
            'avg': hours,
            'min': hours,
            'max': hours,
            'unit': 'hours',
            'dimension': 'sleep',
            'entries': entries,
            'stages': summary.stageMinutes,
            'bedtime': Timestamp.fromDate(summary.bedtime),
            'wakeTime': Timestamp.fromDate(summary.wakeTime),
            // Time in bed, not measured sleep, on nights without a wearable.
            'measure': summary.fromInBed ? 'inBed' : FieldValue.delete(),
            'source': 'apple_health',
            'syncedAt': FieldValue.serverTimestamp(),
          },
          'date': day,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    }

    await _deleteMetricForMissingDays(
      uid,
      writes,
      'sleep',
      start: start,
      end: end,
      daysWithData: daysWithData,
    );
  }

  /// Heart rate over one night, for its sleeping heart rate. A failed read
  /// leaves it out rather than stopping the sleep sync.
  Future<List<({DateTime time, double bpm})>> _sleepHeartRateReadings(
    DateTime start,
    DateTime end,
  ) async {
    try {
      final points = await _health.getHealthDataFromTypes(
        startTime: start,
        endTime: end,
        types: [HealthDataType.HEART_RATE],
      );
      return [
        for (final point in points)
          if (point.value case final NumericHealthValue value)
            (time: point.dateFrom, bpm: value.numericValue.toDouble()),
      ];
    } catch (error) {
      debugPrint('HealthService: no heart rate for sleeping HR: $error');
      return const [];
    }
  }

  VivordoSleepStage? _sleepStageForType(HealthDataType type) {
    switch (type) {
      case HealthDataType.SLEEP_ASLEEP:
        return VivordoSleepStage.unspecified;
      case HealthDataType.SLEEP_AWAKE:
        return VivordoSleepStage.awake;
      case HealthDataType.SLEEP_LIGHT:
        return VivordoSleepStage.core;
      case HealthDataType.SLEEP_DEEP:
        return VivordoSleepStage.deep;
      case HealthDataType.SLEEP_REM:
        return VivordoSleepStage.rem;
      case HealthDataType.SLEEP_IN_BED:
        return VivordoSleepStage.inBed;
      default:
        return null;
    }
  }

  Future<void> syncToFirestore({int daysBack = 30}) {
    final activeSync = _activeSync;
    if (activeSync != null) {
      // The running sync already covers this window; only a longer one
      // queues another pass.
      if (daysBack > _runningSyncDays && daysBack > _pendingSyncDays) {
        _pendingSyncDays = daysBack;
      }
      debugPrint('[HealthService] Duplicate sync request reused.');
      return activeSync;
    }
    if (daysBack > _pendingSyncDays) _pendingSyncDays = daysBack;

    final worker = _drainSyncQueue();
    _activeSync = worker;
    return worker.whenComplete(() {
      if (identical(_activeSync, worker)) _activeSync = null;
    });
  }

  Future<void> _drainSyncQueue() async {
    while (_pendingSyncDays > 0) {
      final daysBack = _pendingSyncDays;
      _pendingSyncDays = 0;
      _runningSyncDays = daysBack;
      try {
        await _performSync(daysBack: daysBack);
      } finally {
        _runningSyncDays = 0;
      }
    }
  }

  Future<void> _performSync({required int daysBack}) => PerformanceTrace.async(
    'health.sync',
    () => _performSyncMeasured(daysBack: daysBack),
  );

  Future<void> _performSyncMeasured({required int daysBack}) async {
    // Someone who hasn't connected Health yet (onboarding asks) isn't shown
    // the permission sheet by a background sync.
    final consent = await getConsent();
    if (!consent.containsValue(true)) return;
    final authorized = await ensureHealthAuthorization();
    if (!authorized) {
      debugPrint(
        '[HealthService] Health authorization unavailable; skipping sync.',
      );
      return;
    }

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    await _refreshWearableConnections(uid);
    final _SyncWrites writes;
    try {
      writes = await _SyncWrites.read(_db, uid, daysBack: daysBack);
    } catch (e) {
      debugPrint('HealthService.syncToFirestore — could not read days: $e');
      return;
    }
    for (final m in kAvailableHealthMetrics) {
      if (consent[m.key] == true) {
        try {
          await PerformanceTrace.async(
            'health.metric.${m.key}',
            () => _syncMetric(
              m.key,
              daysBack: daysBack,
              refreshWearableConnections: false,
              into: writes,
            ),
          );
        } catch (e) {
          // One metric failing (e.g. permissions) shouldn't stop the others.
          debugPrint('HealthService.syncToFirestore — skipped ${m.key}: $e');
        }
      }
    }
    try {
      await _commit(uid, writes);
    } catch (e) {
      debugPrint('HealthService.syncToFirestore — commit failed: $e');
      return;
    }
    // Only fresh Health data moves the stress score. A sync that changed
    // nothing leaves it to the timed reading (main.dart), which keeps the
    // gap the BaaS merges readings within.
    if (writes.length > 0 || writes.heartRates.isNotEmpty) {
      StressScoreService.computeAndSave(
        uid: uid,
        force: true,
      ).catchError((_) {});
    }
  }

  Future<void> syncToday() => syncToFirestore(daysBack: 1);

  static const _sleepObserverChannel = MethodChannel(
    'com.vivordo.health/sleep_observer',
  );

  /// Syncs today's sleep whenever new sleep reaches the iPhone's Health
  /// store, even with Vivordo in the background, so last night shows up
  /// without opening Apple Health. HealthKit wakes the app for it
  /// (ios/Runner/AppDelegate.swift, SleepObserver), which waits for the
  /// reply, so this always returns.
  static void listenForNewSleep() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    _sleepObserverChannel.setMethodCallHandler((call) async {
      if (call.method != 'sleepChanged') return;
      if (FirebaseAuth.instance.currentUser == null) return;
      try {
        if ((await _instance.getConsent())['sleep'] != true) return;
        debugPrint('[HealthService] New sleep in Health; syncing.');
        await _instance.syncMetric('sleep', daysBack: 1);
      } catch (e) {
        debugPrint('[HealthService] Sleep observer sync failed: $e');
      }
    });
    _sleepObserverChannel.invokeMethod<void>('ready').catchError((_) {});
  }

  /// Returns walking/running distance recorded by HealthKit in the supplied
  /// interval. HealthKit reports these samples in metres, so the public value
  /// is converted to kilometres for workout records.
  ///
  /// A null result means Health access is unavailable. A zero result means
  /// access succeeded but HealthKit has not recorded distance for the interval.
  Future<double?> readWalkingRunningDistanceKm({
    required DateTime start,
    DateTime? end,
  }) async {
    if (!await ensureHealthAuthorization()) return null;

    try {
      await _health.configure();
      final points = await _health.getHealthDataFromTypes(
        startTime: start,
        endTime: end ?? DateTime.now(),
        types: const [HealthDataType.DISTANCE_WALKING_RUNNING],
      );
      final uniquePoints = _health.removeDuplicates(points);
      var metres = 0.0;
      for (final point in uniquePoints) {
        if (point.value is! NumericHealthValue) continue;
        metres += (point.value as NumericHealthValue).numericValue.toDouble();
      }
      return metres / 1000;
    } catch (error) {
      debugPrint(
        '[HealthService] Could not read workout distance from HealthKit: $error',
      );
      return null;
    }
  }

  // ─── Raw intraday samples for the BaaS ─────────────────────────────────────

  /// Metrics the BaaS actually reads, with the unit string its loader expects.
  /// Anything not in this map is not worth the payload bytes.
  static const _baasRawMetrics = <String, String>{
    'heart_rate': 'bpm',
    'resting_heart_rate': 'bpm',
    'hrv': 'ms',
    'respiratory_rate': 'brpm',
    'blood_oxygen': '%',
    'steps': 'steps',
    'exercise_time': 'min',
    'sleep': 'hours',
  };

  /// Metrics where the hour's value is a TOTAL, not a reading.
  ///
  /// These must be summed per hour, never subsampled. The BaaS does
  /// `steps_sum = sum(values in the window)`, so handing it 6 of an hour's 120
  /// step samples would not thin the data, it would silently report a
  /// twentieth of the user's activity — and the activity channel is
  /// protective, so under-reporting movement inflates the stress score.
  /// Point-in-time metrics (HR, HRV, SpO2, RR) have the opposite requirement:
  /// summing them is meaningless, and the spread within the hour is real
  /// signal, so those get thinned instead.
  static const _cumulativeMetrics = {
    'steps',
    'exercise_time',
    'active_calories',
  };

  /// Cap on samples kept per metric per hour.
  ///
  /// Not arbitrary: the BaaS preprocessor buckets everything into one-hour
  /// windows, requires >= 3 HR samples/hour to pass its quality gate, and
  /// derives its sleep-fragmentation channel from the SD of HR *within* the
  /// hour. Six preserves both — a real SD and a comfortable margin over the
  /// gate — while cutting an Apple Watch's ~120 readings/hour by 20x.
  /// Collapsing to one sample per hour would silently kill the fragmentation
  /// channel, because SD is undefined for a single value.
  static const _maxSamplesPerHour = 6;

  /// Reads raw intraday HealthKit points and returns them in the BaaS sample
  /// shape, sorted oldest first.
  ///
  /// WHY THIS EXISTS
  /// ───────────────
  /// `_writeDataPoints` aggregates every reading into one daily bucket and
  /// throws the timestamps away, so StressScoreService had to *reconstruct*
  /// fake intraday samples from those daily averages — one HR point pinned at
  /// 12:00, HRV at 06:00, steps smeared across the day by fixed fractions.
  /// That was survivable while the score was a single daily composite. It is
  /// fatal to an intraday score: scoring at 09:00 and at 21:00 produced
  /// byte-identical payloads, so an accumulating score would have had nothing
  /// to accumulate. The raw points were always there — HealthKit returns them
  /// on the very same call the aggregator uses — they were just discarded.
  ///
  /// Only [daysBack] days are read. Raw resolution matters for the days being
  /// scored; the older history behind it exists purely to seed 14-day rolling
  /// baselines, and daily aggregates are sufficient for that (see
  /// StressScoreService._buildPayload, which stitches the two together).
  Future<List<Map<String, dynamic>>> getRawSamplesForBaas({
    int daysBack = 3,
  }) async {
    final consent = await getConsent();
    final now = DateTime.now();
    final start = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(Duration(days: daysBack - 1));

    try {
      await _health.configure();
    } catch (e) {
      debugPrint('[HealthService] getRawSamplesForBaas configure failed: $e');
      return [];
    }

    final out = <Map<String, dynamic>>[];

    for (final entry in _baasRawMetrics.entries) {
      final def = kMetricByKey[entry.key];
      if (def == null || def.platformType == null) continue;
      if (consent[entry.key] != true) continue;

      List<HealthDataPoint> points;
      try {
        points = await _health.getHealthDataFromTypes(
          startTime: start,
          endTime: now,
          types: entry.key == 'sleep'
              ? [HealthDataType.SLEEP_ASLEEP, ...kSleepStageTypes]
              : [def.platformType!],
        );
      } catch (e) {
        // One metric failing must not cost us the rest of the payload.
        debugPrint('[HealthService] getRawSamplesForBaas(${entry.key}): $e');
        continue;
      }
      if (points.isEmpty) continue;

      final unique = _health.removeDuplicates(points);
      if (entry.key == 'sleep') {
        out.addAll(_sleepPointsToBaasSamples(unique, entry.value));
      } else {
        out.addAll(_pointsToBaasSamples(entry.key, entry.value, unique));
      }
    }

    out.sort(
      (a, b) => (a['timestamp'] as String).compareTo(b['timestamp'] as String),
    );
    debugPrint(
      '[HealthService] getRawSamplesForBaas: ${out.length} raw sample(s) '
      'across $daysBack day(s)',
    );
    return out;
  }

  List<Map<String, dynamic>> _sleepPointsToBaasSamples(
    List<HealthDataPoint> points,
    String unit,
  ) {
    final intervals = <SleepInterval>[];
    for (final point in points) {
      final stage = _sleepStageForType(point.type);
      if (stage == null || !point.dateTo.isAfter(point.dateFrom)) continue;
      intervals.add(
        SleepInterval(stage: stage, start: point.dateFrom, end: point.dateTo),
      );
    }

    return summarizeSleepByWakeDay(intervals)
        .expand(
          (summary) => summary.asleepIntervals.map((interval) {
            final duration = interval.end
                .difference(interval.start)
                .inSeconds
                .toDouble();
            return {
              'metric_type': 'sleep',
              'timestamp': _fmtUtcTimestamp(interval.start),
              'value': duration / 3600,
              'unit': unit,
              'source': 'apple_health',
              'duration_seconds': duration,
              // Used only while assembling the stress payload. A sleep
              // interval can start before midnight, while its canonical daily
              // metric is keyed by the day on which the user woke up.
              '_metric_date': localDayKey(summary.date),
            };
          }),
        )
        .toList(growable: false);
  }

  /// Converts HealthKit points for one metric into BaaS samples: summed per
  /// hour for cumulative metrics, thinned per hour for point-in-time ones, and
  /// passed through intact for sleep intervals.
  List<Map<String, dynamic>> _pointsToBaasSamples(
    String metricKey,
    String unit,
    List<HealthDataPoint> points,
  ) {
    // Group by UTC hour so the per-window rules apply per window, rather than
    // letting a busy morning starve the evening of samples.
    final byHour = <DateTime, List<HealthDataPoint>>{};

    for (final p in points) {
      if (p.value is! NumericHealthValue) continue;
      final from = p.dateFrom.toUtc();
      final hour = DateTime.utc(from.year, from.month, from.day, from.hour);
      byHour.putIfAbsent(hour, () => []).add(p);
    }

    double valueOf(HealthDataPoint p) =>
        (p.value as NumericHealthValue).numericValue.toDouble();

    final samples = <Map<String, dynamic>>[];
    final hours = byHour.keys.toList()..sort();

    for (final hour in hours) {
      final bucket = byHour[hour]!
        ..sort((a, b) => a.dateFrom.compareTo(b.dateFrom));

      // ── Cumulative: one summed sample per hour ──────────────────────────
      if (_cumulativeMetrics.contains(metricKey)) {
        final total = bucket.fold<double>(0.0, (a, p) => a + valueOf(p));
        if (total <= 0) continue;
        samples.add({
          'metric_type': metricKey,
          'timestamp': _fmtUtcTimestamp(hour),
          'value': total,
          'unit': unit,
          'source': 'apple_health',
          'duration_seconds': 3600.0,
        });
        continue;
      }

      // ── Sleep: intervals pass through intact ────────────────────────────
      // The BaaS derives which hours count as sleep windows from
      // timestamp + duration_seconds, and a night is only a handful of
      // intervals, so there is nothing here worth thinning.
      if (metricKey == 'sleep') {
        for (final p in bucket) {
          final secs = p.dateTo.difference(p.dateFrom).inSeconds.toDouble();
          final duration = secs > 0 ? secs : valueOf(p) * 60.0;
          samples.add({
            'metric_type': metricKey,
            'timestamp': _fmtUtcTimestamp(p.dateFrom),
            'value': duration / 3600.0, // hours, matching the unit
            'unit': unit,
            'source': 'apple_health',
            'duration_seconds': duration,
          });
        }
        continue;
      }

      // ── Point-in-time: thin, preserving the within-hour spread ──────────
      for (final p in _thin(bucket, _maxSamplesPerHour)) {
        var value = valueOf(p);
        if (metricKey == 'blood_oxygen') {
          // Mirrors _buildValueMap: HealthKit reports SpO2 as a 0-1 fraction
          // on some sources and 0-100 on others. The BaaS range-checks this
          // against 70-100 and would silently drop every fractional reading.
          value = value <= 1 ? value * 100 : value;
        }
        samples.add({
          'metric_type': metricKey,
          'timestamp': _fmtUtcTimestamp(p.dateFrom),
          'value': value,
          'unit': unit,
          'source': 'apple_health',
          'duration_seconds': null,
        });
      }
    }

    return samples;
  }

  /// Evenly spaced subsample of [items], preserving the first element.
  List<T> _thin<T>(List<T> items, int max) {
    if (items.length <= max) return items;
    final step = items.length / max;
    final out = <T>[];
    for (var i = 0; i < max; i++) {
      out.add(items[(i * step).floor().clamp(0, items.length - 1)]);
    }
    return out;
  }

  /// "YYYY-MM-DDTHH:MM:SS+00:00" — Python's datetime.fromisoformat rejects a
  /// bare "Z" before 3.11, and the BaaS payload contract predates its move
  /// to 3.12.
  static String _fmtUtcTimestamp(DateTime dt) {
    final u = dt.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year}-${two(u.month)}-${two(u.day)}T'
        '${two(u.hour)}:${two(u.minute)}:${two(u.second)}+00:00';
  }

  // ─── Internal helpers ──────────────────────────────────────────────────────

  bool _usesDailyTotals(HealthDataType type) {
    return type == HealthDataType.ACTIVE_ENERGY_BURNED ||
        type == HealthDataType.DISTANCE_WALKING_RUNNING;
  }

  Future<void> _syncStepTotals(
    String uid,
    _SyncWrites writes, {
    int daysBack = 30,
  }) async {
    // Apple Health's total, including steps a wearable wrote to HealthKit.
    // With WHOOP connected, the server also saves WHOOP's own count
    // (whoopSum, functions/whoop_steps.js) and the day keeps the larger.
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final daysWithData = <String>{};
    var daysWritten = 0;
    final hours = await _hourlyStepTotals(
      today.subtract(Duration(days: daysBack - 1)),
      now,
    );

    for (var i = 0; i < daysBack; i++) {
      final day = today.subtract(Duration(days: i));
      final end = i == 0 ? now : day.add(const Duration(days: 1));
      final dayKey = localDayKey(day);
      final dayHours = hours[dayKey];
      var total =
          dayStepTotal(dayHours) ??
          (await _health.getTotalStepsInInterval(day, end))?.toDouble();

      // The plugin reports "no statistics" as 0, not null, and on this device
      // it returned 0 for days Apple Health shows steps for. Writing that 0
      // overwrote saved totals, so a 0 must be confirmed by raw samples; a
      // day with no samples is skipped rather than zeroed.
      if (total == null || total == 0) {
        debugPrint(
          'HealthService.syncMetric(steps): total API returned $total for ${localDayKey(day)}. Trying raw step samples.',
        );
        total = await _readRawStepTotal(day, end);
        if (total == null) {
          debugPrint(
            'HealthService.syncMetric(steps): no raw step data returned for ${localDayKey(day)}',
          );
          continue;
        }
      }

      daysWithData.add(dayKey);
      final ref = _db
          .collection('users')
          .doc(uid)
          .collection('metrics_daily')
          .doc(dayKey);
      final whoop =
          ((await writes.day(ref))?['steps'] as Map?)?['whoopSum'] as num?;
      final fromWhoop = whoop != null && whoop > total;
      await writes.set(ref, {
        'steps': {
          'healthSum': total,
          'sum': fromWhoop ? whoop : total,
          'avg': fromWhoop ? whoop : total,
          'unit': 'steps',
          'dimension': 'activity',
          'source': fromWhoop ? 'whoop' : 'apple_health',
          // Only when the hours account for the day (a raw-sample fallback
          // total has no hourly split).
          if (dayHours != null && dayHours.fold<int>(0, (a, b) => a + b) > 0)
            'byHour': dayHours,
          'syncedAt': FieldValue.serverTimestamp(),
        },
        'date': dayKey,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      daysWritten++;
    }

    if (daysWritten == 0) return;
    await _deleteMetricForMissingDays(
      uid,
      writes,
      'steps',
      start: today.subtract(Duration(days: daysBack - 1)),
      end: now,
      daysWithData: daysWithData,
    );
  }

  /// Steps per local hour for each day from [start] to [end], for the
  /// detail screen's "usual for this time of day". Empty if unavailable.
  Future<Map<String, List<int>>> _hourlyStepTotals(
    DateTime start,
    DateTime end,
  ) async {
    try {
      final points = await _health.getHealthIntervalDataFromTypes(
        startDate: start,
        endDate: end,
        types: [HealthDataType.STEPS],
        interval: const Duration(hours: 1).inSeconds,
      );
      final days = <String, List<int>>{};
      for (final point in points) {
        if (point.value is! NumericHealthValue) continue;
        final at = point.dateFrom.toLocal();
        days.putIfAbsent(localDayKey(at), () => List.filled(24, 0))[at.hour] +=
            (point.value as NumericHealthValue).numericValue.round();
      }
      return days;
    } catch (e) {
      debugPrint('HealthService.syncMetric(steps): hourly totals failed: $e');
      return const {};
    }
  }

  Future<double?> _readRawStepTotal(DateTime start, DateTime end) async {
    final points = await _health.getHealthDataFromTypes(
      startTime: start,
      endTime: end,
      types: [HealthDataType.STEPS],
    );

    return largestSourceStepTotal([
      for (final point in points)
        if (point.value is NumericHealthValue)
          (
            source: point.sourceId,
            steps: (point.value as NumericHealthValue).numericValue.toDouble(),
          ),
    ]);
  }

  Future<void> _deleteMetricForMissingDays(
    String uid,
    _SyncWrites writes,
    String metricKey, {
    required DateTime start,
    required DateTime end,
    required Set<String> daysWithData,
  }) async {
    // Applies per day: every day the read did not produce data is protected,
    // including when other days in the same query did produce some.
    if (!readMayClearMissingDays(
      metricKey: metricKey,
      readCoveredAnyDay: daysWithData.isNotEmpty,
    )) {
      return;
    }

    final startDay = DateTime(start.year, start.month, start.day);
    final endDay = DateTime(end.year, end.month, end.day);
    final days = endDay.difference(startDay).inDays + 1;
    if (days <= 0) return;

    for (var i = 0; i < days; i++) {
      final dayKey = localDayKey(startDay.add(Duration(days: i)));
      if (daysWithData.contains(dayKey)) continue;

      final ref = _db
          .collection('users')
          .doc(uid)
          .collection('metrics_daily')
          .doc(dayKey);
      final existing = await writes.day(ref);
      if (metricKey != 'steps' &&
          _connectedWearableHasPriority(existing, metricKey)) {
        continue;
      }
      if (metricKey == 'exercise_time') {
        final exerciseTime =
            existing?['exercise_time'] as Map<String, dynamic>?;
        final workoutMinutes =
            (exerciseTime?['workoutMinutes'] as num?)?.toDouble() ?? 0;
        if (workoutMinutes > 0) {
          await writes.set(ref, {
            'exercise_time': {
              ...?exerciseTime,
              'healthSum': 0,
              'workoutMinutes': workoutMinutes,
              'sum': workoutMinutes,
              'unit': 'min',
              'dimension': 'activity',
            },
            'date': dayKey,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } else {
          await writes.set(ref, {metricKey: FieldValue.delete()});
        }
      } else {
        await writes.set(ref, {
          metricKey: FieldValue.delete(),
          if (metricKey == 'sleep') 'sleeping_heart_rate': FieldValue.delete(),
        });
      }
    }
  }

  Future<void> _setConsent(String metricKey, bool value) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    await _db.collection('users').doc(uid).update({
      'healthKitConsent.$metricKey': value,
    });
  }

  Future<Set<String>> _writeDataPoints(
    String uid,
    _SyncWrites writes,
    HealthMetricDef def,
    List<HealthDataPoint> dataPoints,
  ) async {
    final Map<String, List<double>> byDay = {};
    final Map<String, List<Map<String, dynamic>>> heartRateEntriesByDay = {};
    final Map<String, List<Map<String, dynamic>>> sleepEntriesByDay = {};
    final Map<String, List<ExerciseSample>> exerciseSamplesByDay = {};
    final Map<String, List<double>> hoursByDay = {};
    for (final point in dataPoints) {
      if (point.value is! NumericHealthValue) continue;
      final day = localDayKey(point.dateFrom);
      final val = (point.value as NumericHealthValue).numericValue.toDouble();
      byDay.putIfAbsent(day, () => []).add(val);
      if (def.type == HealthDataType.ACTIVE_ENERGY_BURNED) {
        hoursByDay.putIfAbsent(
          day,
          () => List.filled(24, 0.0),
        )[point.dateFrom.toLocal().hour] += val;
      }
      if (def.type == HealthDataType.HEART_RATE) {
        heartRateEntriesByDay.putIfAbsent(day, () => []).add({
          'bpm': val,
          'timestamp': Timestamp.fromDate(point.dateFrom),
        });
      }
      if (def.type == HealthDataType.EXERCISE_TIME) {
        exerciseSamplesByDay.putIfAbsent(day, () => []).add((
          source: point.sourceId,
          from: point.dateFrom,
          to: point.dateTo,
          minutes: val,
        ));
      }
      if (def.type == HealthDataType.SLEEP_ASLEEP) {
        sleepEntriesByDay.putIfAbsent(day, () => []).add({
          'start': Timestamp.fromDate(point.dateFrom),
          'end': Timestamp.fromDate(point.dateTo),
          'minutes': val,
        });
      }
    }

    if (byDay.isEmpty) return {};

    final workoutWindows = def.type == HealthDataType.EXERCISE_TIME
        ? await _workoutWindows(uid, dataPoints)
        : const <WorkoutWindow>[];

    final daysWithData = <String>{};
    for (final entry in byDay.entries) {
      final day = entry.key;
      daysWithData.add(day);
      final vals = entry.value;
      final ref = _db
          .collection('users')
          .doc(uid)
          .collection('metrics_daily')
          .doc(day);
      final existing = await writes.day(ref);
      final payload = _buildValueMap(def.type, vals);
      if (hoursByDay[day] case final hours?) {
        payload['avg'] = payload['sum'];
        payload['byHour'] = [for (final h in hours) h.round()];
      }
      if (def.type == HealthDataType.EXERCISE_TIME) {
        final existingExerciseTime =
            existing?['exercise_time'] as Map<String, dynamic>?;
        final healthHours = healthExerciseMinutesByHour(
          exerciseSamplesByDay[day] ?? const [],
          workoutWindows,
        );
        final healthMinutes = healthHours.fold(0.0, (a, b) => a + b);
        final workoutMinutes =
            (existingExerciseTime?['workoutMinutes'] as num?)?.toDouble() ?? 0;
        payload['healthSum'] = healthMinutes;
        // When in the day they happened, for Effort's hour-by-hour totals.
        payload['healthByHour'] = [
          for (final m in healthHours) (m * 10).round() / 10,
        ];
        payload['workoutMinutes'] = workoutMinutes;
        payload['sum'] = healthMinutes + workoutMinutes;
      }
      if (def.type == HealthDataType.HEART_RATE) {
        final entries = heartRateEntriesByDay[day] ?? const [];
        entries.sort((a, b) {
          final aTime = a['timestamp'] as Timestamp;
          final bTime = b['timestamp'] as Timestamp;
          return aTime.compareTo(bTime);
        });
        payload['entries'] = entries;
        await writes.set(ref, {
          'heart_rate_sources': {
            'apple_health': {
              ...payload,
              'source': 'apple_health',
              'syncedAt': FieldValue.serverTimestamp(),
            },
          },
        });
        final shown = {
          'heart_rate': {...payload, 'source': 'apple_health'},
          'date': day,
        };
        if (mergeWouldChange(existing, shown)) {
          writes.heartRates[day] = Map<String, dynamic>.from(payload);
        }
        continue;
      }
      if (_connectedWearableHasPriority(existing, def.key)) {
        continue;
      }
      if (def.type == HealthDataType.SLEEP_ASLEEP) {
        final entries = sleepEntriesByDay[day] ?? const [];
        entries.sort((a, b) {
          final aTime = a['start'] as Timestamp;
          final bTime = b['start'] as Timestamp;
          return aTime.compareTo(bTime);
        });
        if (entries.isNotEmpty) {
          payload['entries'] = entries;
          payload['bedtime'] = entries.first['start'];
          payload['wakeTime'] = entries
              .map((entry) => entry['end'] as Timestamp)
              .reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
        }
      }

      if (def.key == 'steps') {
        debugPrint('DEBUG STEPS: Preparing Firebase write for $day');
        debugPrint('DEBUG STEPS: Values = $vals');
        debugPrint('DEBUG STEPS: Payload = $payload');
      }

      await writes.set(ref, {
        def.key: {
          ...payload,
          'source': 'apple_health',
          'syncedAt': FieldValue.serverTimestamp(),
        },
        'date': day,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    return daysWithData;
  }

  /// Start and end of every in-app workout that could overlap [points], so
  /// Health exercise minutes recorded during them are not counted twice.
  /// A failed read keeps the old additive total rather than dropping the sync.
  Future<List<WorkoutWindow>> _workoutWindows(
    String uid,
    List<HealthDataPoint> points,
  ) async {
    if (points.isEmpty) return const [];
    final earliest = points
        .map((point) => point.dateFrom)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    try {
      final snapshot = await _db
          .collection('users')
          .doc(uid)
          .collection('workouts')
          .where(
            'completedAt',
            isGreaterThanOrEqualTo: Timestamp.fromDate(earliest),
          )
          .get();
      return [
        for (final doc in snapshot.docs)
          if (doc.data()['startedAt'] case final Timestamp start)
            if (doc.data()['completedAt'] case final Timestamp end)
              (start: start.toDate(), end: end.toDate()),
      ];
    } catch (error) {
      debugPrint('HealthService: could not read workouts for overlap: $error');
      return const [];
    }
  }

  /// Makes Apple Health the displayed heart rate for each synced day unless a
  /// WHOOP strap reported within the last five minutes.
  ///
  /// One transaction for every day, not one per day: each commit makes every
  /// live metrics window re-send its documents, and a 30-day sync used to
  /// commit up to 30 times here. Sync windows are at most 30 days, well under
  /// the per-transaction write limit.
  Future<void> _promoteAppleHeartRateIfBleStale(
    String uid,
    Map<String, Map<String, dynamic>> payloadsByDay,
  ) async {
    if (payloadsByDay.isEmpty || !canRunForegroundTransaction) return;
    final days = payloadsByDay.keys.toList(growable: false);
    final references = [
      for (final day in days)
        _db.collection('users').doc(uid).collection('metrics_daily').doc(day),
    ];
    await _db.runTransaction((transaction) async {
      requireForegroundTransaction();
      // Firestore transactions must finish every read before any write.
      final snapshots = [
        for (final reference in references) await transaction.get(reference),
      ];
      for (var i = 0; i < days.length; i++) {
        final sources = snapshots[i].data()?['heart_rate_sources'] as Map?;
        final whoopBle = sources?['whoop_ble'] as Map?;
        final rawLastReading = whoopBle?['lastReadingAt'];
        final lastReadingAt = rawLastReading is Timestamp
            ? rawLastReading.toDate()
            : null;
        final bluetoothIsFresh =
            lastReadingAt != null &&
            DateTime.now().difference(lastReadingAt) <=
                const Duration(minutes: 5);
        if (bluetoothIsFresh) continue;
        transaction.set(references[i], {
          'heart_rate': {
            ...payloadsByDay[days[i]]!,
            'source': 'apple_health',
            'syncedAt': FieldValue.serverTimestamp(),
          },
          'date': days[i],
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
    });
  }

  Map<String, dynamic> _buildValueMap(HealthDataType type, List<double> vals) {
    double sum() => vals.fold(0.0, (a, b) => a + b);
    double avg() => sum() / vals.length;
    double min() => vals.reduce((a, b) => a < b ? a : b);
    double max() => vals.reduce((a, b) => a > b ? a : b);
    double normalizePercent(double value) => value <= 1 ? value * 100 : value;

    switch (type) {
      // ── Cumulative (sum is meaningful) ──────────────────────────────────────
      case HealthDataType.STEPS:
        return {
          'sum': sum(),
          'avg': avg(),
          'unit': 'steps',
          'dimension': 'activity',
        };
      case HealthDataType.ACTIVE_ENERGY_BURNED:
        return {
          'sum': sum(),
          'avg': avg(),
          'unit': 'kcal',
          'dimension': 'activity',
        };
      case HealthDataType.EXERCISE_TIME:
        return {
          'sum': sum(),
          'avg': avg(),
          'unit': 'min',
          'dimension': 'activity',
        };
      case HealthDataType.DISTANCE_WALKING_RUNNING:
        return {
          'sum': sum() / 1000,
          'avg': avg() / 1000,
          'unit': 'km',
          'dimension': 'activity',
        };
      // ── Point-in-time averages ───────────────────────────────────────────────
      case HealthDataType.HEART_RATE:
      case HealthDataType.RESTING_HEART_RATE:
        return {
          'avg': avg(),
          'min': min(),
          'max': max(),
          'unit': 'bpm',
          'dimension': 'cardiovascular',
        };

      case HealthDataType.HEART_RATE_VARIABILITY_SDNN:
        final hrvAvg = avg();
        final stress = ((1.0 - (hrvAvg.clamp(0, 100) / 100)) * 100).clamp(
          0.0,
          100.0,
        );
        return {
          'avg': hrvAvg,
          'stressScore': stress,
          'unit': 'ms',
          'dimension': 'stress',
        };

      case HealthDataType.BLOOD_OXYGEN:
        return {
          'avg': normalizePercent(avg()),
          'min': normalizePercent(min()),
          'max': normalizePercent(max()),
          'unit': '%',
          'dimension': 'cardiovascular',
        };

      case HealthDataType.RESPIRATORY_RATE:
        return {
          'avg': avg(),
          'min': min(),
          'max': max(),
          'unit': 'brpm',
          'dimension': 'respiratory',
        };

      // ── Sleep (health package returns minutes for interval-based sleep data) ─
      case HealthDataType.SLEEP_ASLEEP:
      case HealthDataType.SLEEP_IN_BED:
        final hours = sum() / 60;
        return {
          'avg': hours,
          'min': min() / 60,
          'max': max() / 60,
          'unit': 'hours',
          'dimension': 'sleep',
        };

      // ── Body metrics ─────────────────────────────────────────────────────────
      case HealthDataType.WEIGHT:
        return {'avg': avg(), 'unit': 'kg', 'dimension': 'body'};
      case HealthDataType.BODY_FAT_PERCENTAGE:
        return {
          'avg': normalizePercent(avg()),
          'unit': '%',
          'dimension': 'body',
        };
      // case HealthDataType.VO2MAX:
      //   return {'avg': avg(), 'unit': 'ml/kg/min', 'dimension': 'fitness'};

      default:
        return {'avg': avg(), 'unit': '', 'dimension': 'other'};
    }
  }
}

/// One Health sync's Firestore writes, committed together at the end.
///
/// Every commit makes each live metrics_daily window re-send all its days,
/// and a sync used to commit about twice per metric (trace 6, Nov 2026:
/// ~25 full re-sends per window in 55 s). The days are read in one query up
/// front instead of a get() per day per metric, and writes that wouldn't
/// change a day are dropped.
class _SyncWrites {
  _SyncWrites._(this._days, this._from, this._to);

  static Future<_SyncWrites> read(
    FirebaseFirestore db,
    String uid, {
    required int daysBack,
  }) async {
    final now = DateTime.now();
    final from = localDayKey(
      DateTime(now.year, now.month, now.day - (daysBack - 1)),
    );
    final to = localDayKey(now);
    final snapshot = await db
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .where(FieldPath.documentId, isGreaterThanOrEqualTo: from)
        .where(FieldPath.documentId, isLessThanOrEqualTo: to)
        .get();
    return _SyncWrites._(
      {for (final doc in snapshot.docs) doc.id: doc.data()},
      from,
      to,
    );
  }

  /// Days as they were when the sync started (null: no document), shared by
  /// every metric of the sync.
  final Map<String, Map<String, dynamic>?> _days;
  final String _from;
  final String _to;
  final _writes =
      <(DocumentReference<Map<String, dynamic>>, Map<String, dynamic>)>[];

  /// Apple Health heart rate to show per day, unless a WHOOP strap is live.
  final heartRates = <String, Map<String, dynamic>>{};

  int get length => _writes.length;

  /// A metric's writes, kept apart until it finishes so a metric that fails
  /// part-way writes nothing, as when each metric committed on its own.
  _SyncWrites metric() => _SyncWrites._(_days, _from, _to);

  void add(_SyncWrites metric) {
    _writes.addAll(metric._writes);
    heartRates.addAll(metric.heartRates);
  }

  Future<Map<String, dynamic>?> day(
    DocumentReference<Map<String, dynamic>> ref,
  ) async {
    final key = ref.id;
    if (_days.containsKey(key)) return _days[key];
    if (key.compareTo(_from) >= 0 && key.compareTo(_to) <= 0) return null;
    // A sample that began before the window (a night, a long reading) lands
    // on the day before it.
    return _days[key] = (await ref.get()).data();
  }

  /// Queues a merge set of [data], unless the day already holds it.
  Future<void> set(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data,
  ) async {
    if (mergeWouldChange(await day(ref), data)) _writes.add((ref, data));
  }

  Future<void> commit(FirebaseFirestore db) async {
    const chunkSize = 400; // Firestore batches are capped at 500 writes.
    for (var i = 0; i < _writes.length; i += chunkSize) {
      final batch = db.batch();
      for (final (ref, data) in _writes.skip(i).take(chunkSize)) {
        batch.set(ref, data, SetOptions(merge: true));
      }
      await batch.commit();
    }
  }
}
