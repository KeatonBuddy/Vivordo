import 'dart:convert';
import '../utils/performance_trace.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:vivordo_health/src/utils/day_key.dart';
import 'package:vivordo_health/src/utils/stress_source_precedence.dart';

import 'health_service.dart';
import 'calendar_baas_context.dart';

/// Posts a BAAS v1 payload to https://vivordo-baas.onrender.com/baas/score
/// and saves the returned score to metrics_daily/{uid}_stress_{date}.
///
/// PAYLOAD CONTRACT (request_loader.py)
/// ─────────────────────────────────────
///   {
///     "user_id":     "firebase_uid",
///     "as_of":       "2026-06-11T14:00:00Z",   // null = now
///     "granularity": "daily",
///     "profile":     { "user_id", "age", "gender", "timezone" },
///     "samples":     [ { "metric_type", "timestamp", "value", "unit",
///                        "source", "duration_seconds" }, ... ],
///     "daily_context": [ { "date", "journal_mood", "self_reported_stress",
///                          "sleep_duration_hours", "exercise_sessions", ... } ]
///   }
///
/// RESPONSE CONTRACT (main.py / firestore_writer.py)
/// ──────────────────────────────────────────────────
///   {
///     "lean": { "score": 42.3, "band": "moderate",
///               "confidence": "high", "coverage_pct": 87.5,
///               "top_drivers": [...], "justification": "..." },
///     "breakdown": { ... },
///     "persisted": false
///   }
///
/// NOTE ON DATA QUALITY
/// ────────────────────
/// The BaaS preprocessor computes hour-matched rolling z-scores over 14 days
/// of INTRADAY samples. The payload is hybrid (see [kRawSampleDays]): the last
/// 3 days carry real HealthKit samples with their timestamps
/// (HealthService.getRawSamplesForBaas), and older days are reconstructed as
/// one point per metric per day from metrics_daily, only to seed the
/// baselines.
///
/// Known limits: hour-of-day baselines come from those daily points, and
/// metrics whose canonical source is WHOOP or Fitbit drop the Apple samples
/// and fall back to the daily point, since those sources are stored daily.
class StressScoreService {
  static const kApiUrl = 'https://vivordo-baas.onrender.com/baas/score';

  /// True while a computeAndSave() network round trip is actually in
  /// flight. The BaaS free-tier backend can cold-start (45-60s+), so UI
  /// listening to this can show a small "Updating…" indicator over the
  /// last-known score instead of the score silently sitting stale with no
  /// sign anything is happening.
  static final ValueNotifier<bool> isComputing = ValueNotifier(false);

  /// Validation / online-learning endpoint. Takes a completed day's metrics
  /// plus that day's 1-5 mood check-in as a supervised label, appends the pair
  /// to the training dataset, and nudges this user's channel weights toward
  /// whatever actually predicts how they said they felt.
  /// See weight_learning.py in the BaaS repo for the full rationale.
  static const kFeedbackUrl = 'https://vivordo-baas.onrender.com/baas/feedback';

  /// Minimum gap between two unforced readings.
  ///
  /// Matches COALESCE_MINUTES in baas_state.py deliberately. The server merges
  /// any two readings that arrive closer together than that window, so calling
  /// more often than this buys nothing and costs a cold-start-prone round trip
  /// on every home screen build. Was 30 minutes, which was fine when the score
  /// was recomputed from scratch once a day and is now too coarse — the
  /// accumulating score wants readings across the day, just not duplicates.
  static const _minMinutesBetweenReadings = 10;

  /// Computes a BaaS stress score from the user's Firestore metrics and saves
  /// the result to metrics_daily/{uid}_stress_{today}.
  ///
  /// [force] — set true when fresh data was just written (mood check-in,
  ///   HealthKit sync) so the score always recomputes regardless of age.
  ///   Default false: skips the API call if a BaaS score already exists for
  ///   today and was computed within the last [_minMinutesBetweenReadings],
  ///   avoiding unnecessary cold-start hits on every home screen load.
  ///
  /// Call fire-and-forget: `StressScoreService.computeAndSave().catchError((_) {})`.
  static Future<void> computeAndSave({String? uid, bool force = false}) {
    final running = _running;
    if (running != null) {
      // One reading at a time. Fresh data that lands mid-reading gets one
      // more reading after it, rather than a second in parallel.
      if (force) _forcedAgain = true;
      return running;
    }
    Future<void> run() async {
      var forced = force;
      do {
        _forcedAgain = false;
        await _computeAndSave(uid: uid, force: forced);
        forced = true;
      } while (_forcedAgain);
    }

    return _running = run().whenComplete(() => _running = null);
  }

  static Future<void>? _running;
  static bool _forcedAgain = false;

  static Future<void> _computeAndSave({
    String? uid,
    required bool force,
  }) async {
    uid ??= FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final today = localDayKey(DateTime.now());

    if (!force) {
      try {
        final snap = await FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .collection('metrics_daily')
            .doc(today)
            .get();
        final stressData = snap.data()?['stress'] as Map?;
        if (stressData?['source'] == 'baas_api') {
          final computedAt = (stressData?['computedAt'] as Timestamp?)
              ?.toDate();
          if (computedAt != null &&
              DateTime.now().difference(computedAt).inMinutes <
                  _minMinutesBetweenReadings) {
            debugPrint(
              'StressScoreService: score is fresh '
              '(${DateTime.now().difference(computedAt).inMinutes} min old), skipping',
            );
            return;
          }
        }
      } catch (_) {}
    }

    isComputing.value = true;
    try {
      final payload = await _buildPayload(uid, today);
      final result = await _callApi(payload);
      if (result != null) await _saveScore(uid, today, result);
    } catch (e, st) {
      debugPrint('StressScoreService.computeAndSave: $e\n$st');
    } finally {
      isComputing.value = false;
    }
  }

  // ── Validation / learning feedback ──────────────────────────────────────────

  /// Maps the home-screen mood labels to the 1-5 ordinal the BaaS expects
  /// (1 = Awful … 5 = Great). Mirrors MOOD_RATING_TO_LABEL in weight_learning.py.
  static const _moodLabelToRating = <String, int>{
    'awful': 1,
    'down': 2,
    'okay': 3,
    'good': 4,
    'great': 5,
  };

  /// Submits every COMPLETE, mood-labelled day that hasn't been sent yet.
  ///
  /// Call this on app launch and after a mood check-in — it is a no-op when
  /// there is nothing eligible, so both triggers are safe and cheap.
  ///
  /// WHY ONLY COMPLETE DAYS — and why a check-in does NOT submit its own day.
  /// The label has to be paired with that day's FULL metrics, and today's are
  /// unfinished: tonight's sleep hasn't happened, steps are still accruing, and
  /// the nocturnal HRV/HR windows that carry most of the physiological signal
  /// don't exist yet. Submitting today's tap against today's half-built day
  /// would train the model on systematically truncated inputs — the single
  /// easiest way to make a learning loop quietly worse than the fixed prior it
  /// started from. So a tap made today is picked up on the NEXT launch, once
  /// its day is closed. In practice that costs a day of latency and buys a
  /// clean dataset.
  ///
  /// Idempotency is enforced on both sides: locally via `baasFeedbackSentAt`
  /// on the day's metrics_daily doc, and server-side per user-day. The local
  /// marker exists to avoid pointless cold-start hits, not for correctness.
  ///
  /// Fire-and-forget: `StressScoreService.submitPendingFeedback().catchError((_) {})`.
  static Future<void> submitPendingFeedback({
    String? uid,
    int lookbackDays = 14,
    int maxPerRun = 5,
  }) async {
    uid ??= FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    try {
      final today = localDayKey(DateTime.now());
      final earliest = localDayKey(
        DateTime.now().subtract(Duration(days: lookbackDays)),
      );
      // Only the lookback window, not every day on record: this runs at launch.
      final snap = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('metrics_daily')
          .where(FieldPath.documentId, isGreaterThanOrEqualTo: earliest)
          .where(FieldPath.documentId, isLessThan: today)
          .get();

      final pending = <String>[];
      for (final doc in snap.docs) {
        final date = doc.id;
        if (date.compareTo(today) >= 0) continue; // today isn't complete yet
        if (date.compareTo(earliest) < 0) continue; // too old to bother

        final data = doc.data();
        final mood = data['mood'] as Map?;
        if (mood == null || mood['label'] == null) continue; // no label
        if (data['baasFeedbackSentAt'] != null) continue; // already sent
        if (!_moodLabelToRating.containsKey(
          (mood['label'] as String).toLowerCase(),
        )) {
          continue;
        }
        pending.add(date);
      }

      pending.sort();
      if (pending.isEmpty) {
        debugPrint('StressScoreService.submitPendingFeedback: nothing pending');
        return;
      }

      // Cap per run: each call is a cold-start-prone HTTP round trip, and the
      // backlog will drain over subsequent launches anyway.
      final batch = pending.length > maxPerRun
          ? pending.sublist(pending.length - maxPerRun)
          : pending;
      debugPrint(
        'StressScoreService.submitPendingFeedback: '
        '${pending.length} pending, submitting ${batch.length}',
      );

      // One payload of history, reused for every labelled day — the BaaS needs
      // the full window regardless of which day it is being asked to label,
      // because the z-scores are computed against a rolling 14-day baseline.
      final basePayload = await _buildPayload(uid, today);

      for (final date in batch) {
        final moodLabel =
            (snap.docs.firstWhere((d) => d.id == date).data()['mood']
                    as Map)['label']
                as String;
        final rating = _moodLabelToRating[moodLabel.toLowerCase()]!;

        final ok = await _postFeedback({
          ...basePayload,
          'date': date,
          'mood_rating': rating,
          'mood_label': moodLabel,
          // Recorded so the confound stays visible in the dataset: this label
          // comes from "How are you feeling?" (affect), not from a stress item.
          // See warning 2 in weight_learning.py.
          'label_source': 'mood_checkin',
        });

        if (ok) {
          await FirebaseFirestore.instance
              .collection('users')
              .doc(uid)
              .collection('metrics_daily')
              .doc(date)
              .set({
                'baasFeedbackSentAt': FieldValue.serverTimestamp(),
              }, SetOptions(merge: true));
        }
      }
    } catch (e, st) {
      // Never let the learning loop break the app — it is an enhancement.
      debugPrint('StressScoreService.submitPendingFeedback: $e\n$st');
    }
  }

  /// JSON plus the signed-in user's Firebase ID token: the scoring service
  /// only acts for the account the token belongs to (Vivordo_BaaS auth.py).
  static Future<Map<String, String>> _headers() async {
    String? token;
    try {
      token = await FirebaseAuth.instance.currentUser?.getIdToken();
    } catch (e) {
      debugPrint('StressScoreService: no ID token: $e');
    }
    return {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  static Future<bool> _postFeedback(Map<String, dynamic> payload) async {
    try {
      final res = await http
          .post(
            Uri.parse(kFeedbackUrl),
            headers: await _headers(),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: _timeoutSeconds));

      if (res.statusCode == 200) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        debugPrint(
          'StressScoreService.feedback[${payload['date']}]: '
          'applied=${body['applied']} n=${body['n_samples']} '
          'predicted=${body['predicted_stress']} target=${body['target_stress']} '
          '— ${body['reason']}',
        );
        // A rejected-but-understood day (e.g. thin coverage) still counts as
        // handled: the sample was stored server-side and re-sending it would
        // only burn another cold start for the same answer.
        return true;
      }
      // 422 = this day is not usable as a label (no metrics for it, bad
      // rating). Retrying will never change that, so mark it done.
      if (res.statusCode == 422) {
        debugPrint(
          'StressScoreService.feedback[${payload['date']}]: '
          '422 — ${res.body}',
        );
        return true;
      }
      debugPrint(
        'StressScoreService.feedback[${payload['date']}]: '
        '${res.statusCode} — ${res.body}',
      );
      return false;
    } catch (e) {
      debugPrint('StressScoreService.feedback[${payload['date']}]: $e');
      return false; // transient — retry on the next launch
    }
  }

  // ── Asset-based test entry point ────────────────────────────────────────────

  /// Loads a BaaS v1 payload from [assetPath], re-dates all timestamps so
  /// the most recent day maps to today, swaps in the real [uid], posts to the
  /// BaaS API, saves the result, and returns the raw response for the debug panel.
  ///
  /// Drop any *.json into assets/test_payloads/ and pass its path here.
  /// Default: assets/test_payloads/test_payload.json
  static Future<Map<String, dynamic>?> computeWithTestPayload({
    String? uid,
    String assetPath = 'assets/test_payloads/test_payload.json',
  }) async {
    uid ??= FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null;
    final today = localDayKey(DateTime.now());

    final raw =
        jsonDecode(await rootBundle.loadString(assetPath))
            as Map<String, dynamic>;
    final payload = _patchTestPayload(raw, uid);
    debugPrint(
      'StressScoreService.test[$assetPath]: '
      '${(payload['samples'] as List).length} samples, '
      'shift → today=$today',
    );

    final result = await _callApi(payload);
    if (result != null) await _saveScore(uid, today, result);
    return result;
  }

  /// Replaces user_id and shifts every timestamp/date so the most recent
  /// day in the file lands on today.  Preserves the +00:00 suffix so
  /// Python's datetime.fromisoformat() (pre-3.11) doesn't reject it.
  static Map<String, dynamic> _patchTestPayload(
    Map<String, dynamic> raw,
    String uid,
  ) {
    final samples = List<Map<String, dynamic>>.from(
      (raw['samples'] as List).map((e) => Map<String, dynamic>.from(e as Map)),
    );
    final context = List<Map<String, dynamic>>.from(
      ((raw['daily_context'] as List?) ?? []).map(
        (e) => Map<String, dynamic>.from(e as Map),
      ),
    );

    // Collect every date mentioned in the payload to find the latest one
    DateTime? latest;
    for (final s in samples) {
      final ts = s['timestamp'] as String?;
      if (ts == null) continue;
      final d = DateTime.tryParse(ts.substring(0, 10));
      if (d != null && (latest == null || d.isAfter(latest))) latest = d;
    }
    for (final c in context) {
      final d = DateTime.tryParse((c['date'] as String?) ?? '');
      if (d != null && (latest == null || d.isAfter(latest))) latest = d;
    }

    if (latest == null) {
      return {
        ...raw,
        'user_id': uid,
        'profile': {...(raw['profile'] as Map? ?? {}), 'user_id': uid},
      };
    }

    final todayUtc = DateTime.utc(
      DateTime.now().year,
      DateTime.now().month,
      DateTime.now().day,
    );
    final latestUtc = DateTime.utc(latest.year, latest.month, latest.day);
    final shiftDays = todayUtc.difference(latestUtc).inDays;

    for (final s in samples) {
      final ts = s['timestamp'] as String?;
      if (ts == null) continue;
      try {
        s['timestamp'] = _fmtTimestamp(
          DateTime.parse(ts).add(Duration(days: shiftDays)),
        );
      } catch (_) {}
    }
    for (final c in context) {
      final d = c['date'] as String?;
      if (d == null) continue;
      try {
        c['date'] = localDayKey(
          DateTime.parse(d).add(Duration(days: shiftDays)),
        );
      } catch (_) {}
    }

    return {
      ...raw,
      'user_id': uid,
      'as_of': DateTime.now().toUtc().toIso8601String(),
      'profile': {...(raw['profile'] as Map? ?? {}), 'user_id': uid},
      'samples': samples,
      'daily_context': context,
    };
  }

  /// Formats a UTC DateTime as "YYYY-MM-DDTHH:MM:SS+00:00"
  /// (Python datetime.fromisoformat pre-3.11 rejects the bare Z suffix).
  static String _fmtTimestamp(DateTime utc) {
    utc = utc.toUtc();
    return '${localDayKey(utc)}T'
        '${utc.hour.toString().padLeft(2, '0')}:'
        '${utc.minute.toString().padLeft(2, '0')}:'
        '${utc.second.toString().padLeft(2, '0')}+00:00';
  }

  // ── Payload assembly ────────────────────────────────────────────────────────

  // Metric types that feed the BaaS. Excludes output types (stress, wellness)
  // so the scorer never reads its own previous output as input.
  static const _inputMetrics = {
    'heart_rate',
    'heart_rate_scan',
    'hrv',
    'hrv_rmssd',
    'resting_heart_rate',
    'sleep',
    'steps',
    'blood_oxygen',
    'respiratory_rate',
    'mood',
  };

  /// How many days of REAL intraday HealthKit samples to send.
  ///
  /// The payload is deliberately hybrid. These recent days carry raw
  /// timestamps because they are the days being scored, and an accumulating
  /// score is only as good as the time resolution underneath it. Everything
  /// older is sent as the existing daily-aggregate reconstruction: its only
  /// job is to seed the BaaS's 14-day rolling baselines, and a baseline does
  /// not care when within the hour a reading happened.
  ///
  /// Sending raw samples for the full history instead would multiply the
  /// payload roughly thirtyfold for no gain in the score, on a mobile
  /// connection, against a free-tier container that cold-starts.
  static const kRawSampleDays = 3;

  static Future<Map<String, dynamic>> _buildPayload(String uid, String today) =>
      PerformanceTrace.async(
        'stress.payload',
        () => _buildPayloadMeasured(uid, today),
      );

  static Future<Map<String, dynamic>> _buildPayloadMeasured(
    String uid,
    String today,
  ) async {
    final db = FirebaseFirestore.instance;
    final nowUtc = DateTime.now().toUtc();
    final calendarContext = CalendarBaasContext.load(nowUtc);

    // Single query for ALL historical metrics — no hard date cap.
    // BaaS builds rolling 14-day baselines, so more history = stronger z-scores.
    // Run in parallel with the user profile fetch and the raw HealthKit read.
    final results = await Future.wait([
      db.collection('users').doc(uid).collection('metrics_daily').get(),
      db.collection('users').doc(uid).get(),
    ]);

    final metricsSnap = results[0] as QuerySnapshot<Map<String, dynamic>>;
    final userSnap = results[1] as DocumentSnapshot<Map<String, dynamic>>;

    // Raw intraday samples for the recent window. Never fatal: if HealthKit is
    // unavailable or unauthorised we fall back to the synthetic reconstruction
    // for every day, which is exactly the pre-existing behaviour.
    List<Map<String, dynamic>> rawSamples = const [];
    try {
      rawSamples = await HealthService().getRawSamplesForBaas(
        daysBack: kRawSampleDays,
      );
    } catch (e) {
      debugPrint(
        'StressScoreService._buildPayload: raw sample read failed, '
        'falling back to daily aggregates: $e',
      );
    }

    // Build lookup: date → full day doc (only days with at least one input metric).
    final docsMap = <String, Map<String, dynamic>>{};

    for (final doc in metricsSnap.docs) {
      final data = doc.data();
      // Skip days that only have output data (stress, wellness) and no inputs.
      if (!_inputMetrics.any((m) => data.containsKey(m))) continue;
      docsMap[doc.id] = data;
    }

    // Raw HealthKit samples must not bypass the canonical source selected by
    // sync precedence. For example, WHOOP sleep and Fitbit HRV should replace
    // Apple samples for that metric/day. Steps remain Apple Health-only.
    rawSamples = filterStressAppleSamplesBySource(rawSamples, docsMap);

    // (date|metric) pairs the retained raw read already covered, so the
    // synthetic reconstruction below can skip competing fabricated points.
    final rawCovered = <String>{};
    for (final sample in rawSamples) {
      final timestamp = sample['timestamp'] as String?;
      final metricDate = sample['_metric_date'] as String?;
      final day =
          metricDate ??
          (timestamp != null && timestamp.length >= 10
              ? timestamp.substring(0, 10)
              : null);
      if (day == null) continue;
      rawCovered.add('$day|${sample['metric_type']}');
    }

    // Sort oldest → newest so BaaS receives chronological samples.
    final dates = docsMap.keys.toList()..sort();
    debugPrint(
      'StressScoreService._buildPayload: '
      '${dates.length} day(s) of history for $uid',
    );

    // User profile — falls back to safe defaults if fields not yet set
    final userData = userSnap.data();
    final age = (userData?['age'] as num?)?.toInt() ?? 30;
    final gender = (userData?['gender'] as String?) ?? 'Other';
    // The DEVICE's current UTC offset — deliberately, even when the profile
    // carries an IANA name.
    //
    // The BaaS needs this to know when the user's day starts; without it an
    // Edmonton user's score would reset at 5 PM local. The reason to prefer
    // the device over the stored profile is that the whole app keys its
    // documents on the device's local date — home_screen and dashboard both
    // stream metrics_daily/{deviceToday}. If the profile said
    // America/Toronto while the user is in Vancouver, the server would resolve
    // a different local_date, _saveScore would write to that day's document,
    // and the score would silently vanish from a home screen still watching
    // the device's day. Sending the device offset makes server and client
    // agree on the day boundary by construction.
    //
    // The cost is that a fixed offset does not know about DST. It is
    // recomputed on every call, so it is always right about *now*; the only
    // error is applying today's offset when grouping historical days, which
    // shifts a baseline window by an hour twice a year. That is a far smaller
    // price than a score that disappears.
    final timezone = _deviceUtcOffset();

    // ── samples ──────────────────────────────────────────────────────────────

    // Raw HealthKit samples first. Camera PPG scans are added independently
    // below from `heart_rate_scan`; they must not depend on the convenience
    // mirror in `heart_rate`, because a later HealthKit sync may replace that
    // mirror while the original scan history remains intact.
    final samples = rawSamples.map((sample) {
      final payloadSample = Map<String, dynamic>.from(sample);
      payloadSample.remove('_metric_date');
      return payloadSample;
    }).toList();

    bool covered(String date, String metric) =>
        rawCovered.contains('$date|$metric');

    for (final date in dates) {
      final day = docsMap[date]!;

      final cameraScanCount = _addCameraHeartRateSamples(
        samples,
        day['heart_rate_scan'] as Map?,
        date: date,
      );

      // A camera scan is also mirrored into `heart_rate` for older consumers.
      // Do not submit that daily average in addition to its real scan entries,
      // or a single scan would influence the scorer twice. HealthKit heart-rate
      // aggregates remain valid alongside camera scans and are still included.
      final heartRate = day['heart_rate'] as Map?;
      final heartRateIsCameraMirror =
          cameraScanCount > 0 && heartRate?['source'] == 'camera_ppg';

      if (!covered(date, 'heart_rate') && !heartRateIsCameraMirror) {
        _addPointSample(
          samples,
          heartRate,
          metricType: 'heart_rate',
          date: date,
          timeUtc: '12:00',
          unit: 'bpm',
        );
      }

      if (!covered(date, 'hrv')) {
        _addPointSample(
          samples,
          day['hrv'] as Map?,
          metricType: 'hrv',
          date: date,
          timeUtc: '06:00',
          unit: 'ms',
        );
      }

      // WHOOP's and Fitbit's overnight RMSSD: a different measure from
      // Health's SDNN, so the BaaS keeps it on its own baseline.
      _addPointSample(
        samples,
        day['hrv_rmssd'] as Map?,
        metricType: 'hrv_rmssd',
        date: date,
        timeUtc: '06:00',
        unit: 'ms',
      );

      if (!covered(date, 'resting_heart_rate')) {
        _addPointSample(
          samples,
          day['resting_heart_rate'] as Map?,
          metricType: 'resting_heart_rate',
          date: date,
          timeUtc: '04:00',
          unit: 'bpm',
        );
      }

      if (!covered(date, 'blood_oxygen')) {
        _addPointSample(
          samples,
          day['blood_oxygen'] as Map?,
          metricType: 'blood_oxygen',
          date: date,
          timeUtc: '07:00',
          unit: '%',
        );
      }

      if (!covered(date, 'respiratory_rate')) {
        _addPointSample(
          samples,
          day['respiratory_rate'] as Map?,
          metricType: 'respiratory_rate',
          date: date,
          timeUtc: '05:00',
          unit: 'brpm',
        );
      }

      final sleepMap = day['sleep'] as Map?;
      final sleepHours = (sleepMap?['avg'] as num?)?.toDouble();
      if (!covered(date, 'sleep') && sleepHours != null && sleepHours > 0) {
        samples.add({
          'metric_type': 'sleep',
          // Sleep is filed under the wake day, so the night began the
          // evening before.
          'timestamp': DateTime.parse(
            '${date}T23:00:00Z',
          ).subtract(const Duration(days: 1)).toIso8601String(),
          'value': sleepHours,
          'unit': 'hours',
          'source': sleepMap?['source'] ?? 'apple_health',
          'duration_seconds': sleepHours * 3600,
        });
      }

      // Distribute daily step total across active hours so the BaaS can
      // classify sedentary vs. active windows for the activity score.
      final stepsMap = day['steps'] as Map?;
      final stepsTotal = (stepsMap?['sum'] as num?)?.toDouble();
      if (!covered(date, 'steps') && stepsTotal != null && stepsTotal > 0) {
        const fractions = {
          6: 0.03,
          7: 0.05,
          8: 0.08,
          9: 0.05,
          10: 0.04,
          11: 0.03,
          12: 0.04,
          13: 0.04,
          14: 0.05,
          15: 0.04,
          16: 0.04,
          17: 0.15,
          18: 0.20,
          19: 0.08,
          20: 0.05,
          21: 0.05,
          22: 0.04,
          23: 0.02,
        };
        for (final e in fractions.entries) {
          samples.add({
            'metric_type': 'steps',
            'timestamp':
                '${date}T${e.key.toString().padLeft(2, '0')}:00:00+00:00',
            'value': (stepsTotal * e.value).roundToDouble(),
            'unit': 'steps',
            'source': stepsMap?['source'] ?? 'apple_health',
            'duration_seconds': 3600,
          });
        }
      }
    }

    debugPrint(
      'StressScoreService._buildPayload: ${samples.length} sample(s) '
      '(${rawSamples.length} raw intraday, tz=$timezone)',
    );

    // ── daily_context ─────────────────────────────────────────────────────────

    final dailyContext = <Map<String, dynamic>>[];

    for (final date in dates) {
      final day = docsMap[date]!;
      final moodMap = day['mood'] as Map?;
      final sleepMap = day['sleep'] as Map?;
      final stepsMap = day['steps'] as Map?;

      if (moodMap == null && sleepMap == null) continue;

      final journalMood = moodMap?['label'] as String?;
      final moodScore = (moodMap?['avg'] as num?)?.toDouble();
      final selfStress = moodScore != null
          ? (100.0 - moodScore).clamp(0.0, 100.0)
          : null;
      final sleepHours = (sleepMap?['avg'] as num?)?.toDouble();
      final stepsTotal = (stepsMap?['sum'] as num?)?.toDouble();

      final ctx = <String, dynamic>{
        'date': date,
        'exercise_sessions': (stepsTotal != null && stepsTotal > 6000) ? 1 : 0,
      };
      if (journalMood != null) ctx['journal_mood'] = journalMood;
      if (selfStress != null) ctx['self_reported_stress'] = selfStress;
      if (sleepHours != null) ctx['sleep_duration_hours'] = sleepHours;

      // When the mood tap actually happened. The BaaS decays the self-report
      // by its age; without this it assumes 09:00 local for every check-in.
      // Absent on days recorded before this field shipped — the BaaS falls
      // back to the old assumption for those, rather than rejecting them.
      final checkInAt = (moodMap?['checkInAt'] as Timestamp?)?.toDate();
      if (checkInAt != null) {
        ctx['check_in_at'] = _fmtTimestamp(checkInAt.toUtc());
      }

      dailyContext.add(ctx);
    }

    return {
      'user_id': uid,
      'as_of': nowUtc.toIso8601String(),
      'calendar_context': await calendarContext,
      // The accumulating path: the BaaS folds this reading into the user's
      // running state instead of recomputing a standalone daily composite.
      // The score it returns starts each local day at the user's personalised
      // anchor and builds from there. `daily` remains supported server-side
      // and is what the feedback/learning payloads still use.
      'granularity': 'intraday',
      'profile': {
        'user_id': uid,
        'age': age,
        'gender': gender,
        'timezone': timezone,
      },
      'samples': samples,
      'daily_context': dailyContext,
    };
  }

  /// The device's current UTC offset as "UTC±HH:MM".
  ///
  /// Dart cannot report an IANA zone name without an extra platform plugin,
  /// and `DateTime.timeZoneName` yields abbreviations ("MDT") that are
  /// ambiguous across regions. The offset is unambiguous today and wrong by an
  /// hour after a DST transition — a trade the BaaS documents in
  /// daytime.resolve_tz and which still beats the ~7-hour error of assuming
  /// UTC. Prefer a real IANA name on the user profile when one is available.
  static String _deviceUtcOffset() {
    final off = DateTime.now().timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    final h = off.inHours.abs().toString().padLeft(2, '0');
    final m = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
    return 'UTC$sign$h:$m';
  }

  // ── HTTP call ───────────────────────────────────────────────────────────────

  // Render.com free-tier cold starts take 45-60 s; one retry handles the
  // dropped-connection case where the container wakes up mid-request.
  static const _timeoutSeconds = 65;

  static Future<Map<String, dynamic>?> _callApi(
    Map<String, dynamic> payload, {
    int retries = 1,
  }) async {
    final body = jsonEncode(payload);
    for (int attempt = 0; attempt <= retries; attempt++) {
      try {
        final response = await http
            .post(Uri.parse(kApiUrl), headers: await _headers(), body: body)
            .timeout(const Duration(seconds: _timeoutSeconds));

        if (response.statusCode == 200) {
          final json = jsonDecode(response.body);
          if (json is Map<String, dynamic>) return json;
        }
        final preview = response.body.length > 300
            ? '${response.body.substring(0, 300)}…'
            : response.body;
        debugPrint(
          'StressScoreService._callApi [${attempt + 1}]: '
          '${response.statusCode} — $preview',
        );
        // 4xx = bad payload, no point retrying
        if (response.statusCode >= 400 && response.statusCode < 500) break;
      } catch (e) {
        debugPrint('StressScoreService._callApi [${attempt + 1}]: $e');
        if (attempt < retries) {
          debugPrint('StressScoreService._callApi: retrying in 5 s…');
          await Future.delayed(const Duration(seconds: 5));
        }
      }
    }
    return null;
  }

  // ── Firestore write ─────────────────────────────────────────────────────────

  /// Parses the BaaS response and persists to metrics_daily.
  ///
  /// INTRADAY response (main.py, granularity=intraday):
  ///   { "score": 61.4,        // the accumulating value — what the home
  ///                           //   screen shows; resets each local day to
  ///                           //   `anchor` and builds from there
  ///     "strain": 68.1,       // the single reading just folded in
  ///     "anchor": 57.3,       // this user's personalised reset point
  ///     "local_date": "2026-08-11",
  ///     "day": { "mean", "median", "min", "max", "n", "final" },
  ///     "lean": { ...the reading's breakdown, unchanged shape... } }
  ///
  /// `avg`/`min`/`max` have been on this document since v1 but every one of
  /// them was written the same single number, because there was only ever one
  /// score per day. They now carry the real distribution across the day, which
  /// is what makes the metrics tab's range and trend meaningful.
  ///
  /// Writes the local date the BaaS resolved rather than the device's, so a
  /// late-evening score lands on the day the server folded it into.
  static Future<void> _saveScore(
    String uid,
    String today,
    Map<String, dynamic> result,
  ) async {
    final lean = result['lean'] as Map<String, dynamic>?;
    final day = result['day'] as Map<String, dynamic>?;

    // Accumulating value when present; otherwise the single reading, so a
    // daily/hourly response still persists exactly as it always did.
    final current =
        (result['score'] as num?)?.toDouble() ??
        (lean?['score'] as num?)?.toDouble();
    if (current == null) return;

    final date = (result['local_date'] as String?) ?? today;

    double? n(String key) => (day?[key] as num?)?.toDouble();

    await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .doc(date)
        .set({
          'stress': {
            // The day's distribution. Falls back to `current` for all three when
            // there is no rollup, preserving the pre-intraday behaviour.
            'avg': n('mean') ?? current,
            'min': n('min') ?? current,
            'max': n('max') ?? current,
            'median': n('median') ?? current,
            // The live value and where the day started, so the UI can show
            // "62, up from 57 this morning" without recomputing anything.
            'current': current,
            'anchor': (result['anchor'] as num?)?.toDouble(),
            'readings': (day?['n'] as num?)?.toInt() ?? 1,
            'unit': 'score',
            'label': result['band'] ?? lean?['band'],
            'confidence': lean?['confidence'],
            'coverage_pct': lean?['coverage_pct'],
            'algorithm_version': lean?['algorithm_version'],
            'justification': lean?['justification'],
            'top_drivers': lean?['top_drivers'],
            'body_strain': lean?['body_strain'] == true,
            // Every signal of the latest reading, measured or not, for the
            // detail screen's "What's moving it" and "Signals today". The
            // BaaS notes are left out: they are developer text (z-scores).
            if ((result['breakdown'] as Map?)?['components'] case final List c)
              'signals': [
                for (final s in c)
                  if (s is Map && s['name'] is String)
                    {
                      'name': s['name'],
                      'weight': s['weight_pct'],
                      'signal': s['signal'],
                      'contribution': s['contribution'],
                    },
              ],
            // Keep each successful score so the detail screen can render a real
            // intraday trend. The service already coalesces nearby readings.
            'entries': FieldValue.arrayUnion([
              {
                'score': current,
                'timestamp': Timestamp.now(),
                'label': result['band'] ?? lean?['band'],
                // This hour against your normal (0–100), before the slow
                // build-up: what a single event's reaction shows up in.
                if (result['strain'] case final num strain)
                  'strain': strain.toDouble(),
              },
            ]),
            'source': 'baas_api',
            'computedAt': FieldValue.serverTimestamp(),
          },
          'date': date,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
  }

  // ── Helpers ─────────────────────────────────────────────────────────────────

  /// Adds one point-in-time sample to [samples] using the `avg` field of [doc].
  static void _addPointSample(
    List<Map<String, dynamic>> samples,
    Map? doc, {
    required String metricType,
    required String date,
    required String timeUtc, // "HH:MM"
    required String unit,
  }) {
    if (doc == null) return;
    final value = (doc['avg'] as num?)?.toDouble();
    if (value == null) return;
    samples.add({
      'metric_type': metricType,
      'timestamp': '${date}T$timeUtc:00+00:00',
      'value': value,
      'unit': unit,
      'source': doc['source'] ?? 'apple_health',
      'duration_seconds': null,
    });
  }

  /// Adds the user's camera PPG scans as real timestamped heart-rate samples.
  ///
  /// New documents contain an `entries` list. For scans saved before that
  /// history existed, the daily `avg` plus `syncedAt` is retained as one
  /// fallback sample. Returns the number of samples added so callers can avoid
  /// also submitting the legacy `heart_rate` mirror for the same scan.
  static int _addCameraHeartRateSamples(
    List<Map<String, dynamic>> samples,
    Map? scan, {
    required String date,
  }) {
    if (scan == null) return 0;

    final seen = <String>{};
    var added = 0;

    void add(num bpm, Object? rawTimestamp) {
      final value = bpm.toDouble();
      if (value <= 0) return;

      final timestamp =
          _firestoreTimestamp(rawTimestamp) ??
          DateTime.tryParse('${date}T12:00:00Z');
      if (timestamp == null) return;

      final formatted = _fmtTimestamp(timestamp);
      final key = '$formatted|${value.toStringAsFixed(3)}';
      if (!seen.add(key)) return;

      samples.add({
        'metric_type': 'heart_rate',
        'timestamp': formatted,
        'value': value,
        'unit': 'bpm',
        'source': 'camera_ppg',
        'duration_seconds': null,
      });
      added++;
    }

    final entries = scan['entries'];
    if (entries is List) {
      for (final entry in entries) {
        if (entry is! Map) continue;
        final bpm = entry['bpm'];
        if (bpm is num) add(bpm, entry['timestamp']);
      }
    }

    if (added == 0 && scan['avg'] is num) {
      add(scan['avg'] as num, scan['syncedAt']);
    }
    return added;
  }

  static DateTime? _firestoreTimestamp(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }
}
