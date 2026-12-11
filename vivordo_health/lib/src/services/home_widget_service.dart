import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:intl/intl.dart';
import 'package:vivordo_health/src/services/activity_goals_service.dart';
import 'package:vivordo_health/src/services/calendar_service.dart';
import 'package:vivordo_health/src/services/outlook_calendar_service.dart';
import 'package:vivordo_health/src/services/daily_priority_service.dart';
import 'package:vivordo_health/src/services/metrics_service.dart';
import 'package:vivordo_health/src/services/workout_service.dart';
import 'package:vivordo_health/src/utils/day_effort.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import 'package:vivordo_health/src/utils/desk_glance.dart';
import 'package:vivordo_health/src/utils/mood_widget_values.dart';
import 'package:vivordo_health/src/utils/training_load_view.dart';
import 'package:vivordo_health/src/utils/units.dart';
import 'package:vivordo_health/src/utils/watch_action.dart';

class HomeWidgetService {
  const HomeWidgetService._();

  static const int siriSnapshotSchemaVersion = 1;

  /// Bumped when a workout recorded on the Watch is saved, so My Day counts
  /// it and the Watch hears what it took.
  static final ValueNotifier<int> watchWorkoutSaved = ValueNotifier<int>(0);

  static const MethodChannel _channel = MethodChannel(
    'com.vivordo.health/home_widgets',
  );
  static String? _lastSignature;
  static String? _lastCalendarSignature;
  static bool _publishing = false;
  static bool _publishingCalendar = false;
  static DateTime? _lastCalendarRefresh;
  static MoodSnapshotPublished? _moodPublished;
  static String? _siriUid;
  static String? _siriGeneration;

  /// A token per signed-in account in Siri's snapshot, so Siri never speaks
  /// one account's data after another signs in.
  static String _siriGenerationFor(String uid) {
    if (_siriUid != uid || _siriGeneration == null) {
      _siriUid = uid;
      _siriGeneration =
          '${DateTime.now().microsecondsSinceEpoch}-${uid.hashCode}';
    }
    return _siriGeneration!;
  }

  static StreamSubscription<List<DailyPriority>>? _prioritySubscription;
  static String? _priorityScope;
  static StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _capacitySubscription;
  static String? _capacityScope;

  /// Keeps the Capacity widget current: Capacity is calculated on the
  /// server (scores_daily) and changes when sleep syncs, a check-in is
  /// answered or yesterday's Effort settles, not only when Home refreshes.
  static void _watchCapacity() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final yesterday = DateFormat(
      'yyyy-MM-dd',
    ).format(DateTime(now.year, now.month, now.day - 1));
    final scope = '${user.uid}|$today';
    if (_capacityScope == scope) return;
    _capacityScope = scope;
    unawaited(_capacitySubscription?.cancel());
    _capacitySubscription = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('scores_daily')
        .where(FieldPath.documentId, whereIn: [yesterday, today])
        .snapshots()
        .listen(
          (snapshot) async {
            if (_capacityScope != scope) return;
            Map<String, dynamic>? day(String key) =>
                snapshot.docs.where((d) => d.id == key).firstOrNull?.data();
            final capacity = day(today)?['capacity'];
            DeskGlance.capacity.value =
                capacity is Map && capacity['score'] is num
                ? (capacity['score'] as num).round()
                : null;
            try {
              await _channel.invokeMethod<void>('updateSnapshot', {
                ...capacityWidgetValues(day(today), day(yesterday)),
                'capacityDay': today,
                ...siriScoreValues(day(today), day(yesterday)),
              });
            } catch (error) {
              debugPrint('Capacity widget update failed: $error');
            }
          },
          onError: (Object error) =>
              debugPrint('Widget Capacity unavailable: $error'),
        );
  }

  static Map<String, String>? _watchUnits;

  /// Settings → Units for the Apple Watch's workouts. Lift weight is saved
  /// in lb and distance in km whatever the choice; the watch converts them
  /// for show and entry.
  static void publishUnits(Units units) {
    if (!Platform.isIOS) return;
    final values = {
      'watchLiftUnit': units.liftWeight.name,
      'watchDistanceUnit': units.distance.name,
    };
    if (mapEquals(values, _watchUnits)) return;
    _watchUnits = values;
    _channel.invokeMethod<void>('updateSnapshot', values).catchError((
      Object error,
    ) {
      _watchUnits = null;
      debugPrint('Watch units update failed: $error');
    });
  }

  static final List<StreamSubscription<Object?>> _watchWorkoutSubscriptions =
      [];
  static String? _watchWorkoutsScope;

  /// The Apple Watch's Workout list: saved workouts, each exercise with its
  /// sets from last time. Refreshed when a template or a workout changes.
  static void _watchWorkoutTemplates() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || _watchWorkoutsScope == user.uid) return;
    final scope = _watchWorkoutsScope = user.uid;
    for (final subscription in _watchWorkoutSubscriptions) {
      unawaited(subscription.cancel());
    }
    _watchWorkoutSubscriptions.clear();
    var templates = const <WorkoutTemplate>[];
    var run = 0;
    Future<void> publish() async {
      final mine = ++run;
      try {
        final shown = templates.take(8).toList(growable: false);
        final last = await WorkoutService.loadLatestExerciseSets(
          shown.expand((t) => t.exercises.map((e) => e.name)),
        );
        if (mine != run || _watchWorkoutsScope != scope) return;
        await _channel.invokeMethod<void>('updateSnapshot', {
          'watchWorkouts': watchWorkoutValues(shown, last),
        });
      } catch (error) {
        debugPrint('Watch workouts update failed: $error');
      }
    }

    void onError(Object error) =>
        debugPrint('Watch workouts unavailable: $error');
    _watchWorkoutSubscriptions
      ..add(
        WorkoutService.watchTemplates().listen((value) {
          templates = value;
          unawaited(publish());
        }, onError: onError),
      )
      ..add(
        WorkoutService.watchRecent(
          limit: 1,
        ).listen((_) => unawaited(publish()), onError: onError),
      );
  }

  static int _accountGeneration = 0;

  static void _watchWidgetPriorities() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final day = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final scope = '${user.uid}|$day';
    if (_priorityScope == scope) return;
    _priorityScope = scope;
    unawaited(_prioritySubscription?.cancel());
    _prioritySubscription = DailyPriorityService.watch(DateTime.now()).listen(
      (priorities) async {
        if (_priorityScope != scope) return;
        try {
          await _channel.invokeMethod<void>('updateSnapshot', {
            'dashboardPrioritiesDay': day,
            'dashboardPriorities': priorities
                .map(
                  (priority) => {
                    'id': priority.id,
                    'habit': priority.habit,
                    'title': priority.title,
                    'source': priority.source,
                    'isAllDay': priority.isAllDay,
                    if (priority.sourceStart != null)
                      'startAt': priority.sourceStart!.millisecondsSinceEpoch,
                    'completed': priority.completed,
                    'time': priority.isAllDay
                        ? 'All day'
                        : priority.sourceStart == null
                        ? 'Anytime'
                        : DateFormat('h:mm a').format(priority.sourceStart!),
                  },
                )
                .toList(),
          });
        } catch (error) {
          debugPrint('Dashboard widget priorities failed: $error');
        }
      },
      onError: (Object error) =>
          debugPrint('Widget priorities unavailable: $error'),
    );
  }

  static String? _lastDemandSignature;
  static String? _lastCapacityLeftSignature;

  /// My Day's live Capacity for the Capacity widget, the Watch and Siri:
  /// this morning's, what's left now and how it steps down as the plan
  /// happens ([capacityLeftPath]), so they stay current between updates.
  static Future<void> _publishCapacityLeft(
    CapacityLeft live,
    List<({DateTime at, double left})> path,
    List<CapacityBlock> blocks, {
    // For the Watch: the rest of today with what each item takes, the
    // priority to move when the plan is short, tomorrow's Demand and when
    // today wraps up.
    List<Map<String, Object>> dayItems = const [],
    Map<String, Object> dayFix = const {},
    int? tomorrowDemand,
    DateTime? wrapUp,
  }) async {
    if (!Platform.isIOS) return;
    DeskGlance.capacityLeft.value = live.left.round();
    final times = [for (final p in path) p.at.millisecondsSinceEpoch];
    final values = [for (final p in path) p.left.round()];
    final day = DateFormat('yyyy-MM-dd').format(path.first.at);
    // Minute-to-minute rebuilds only send when a number moves.
    final signature =
        '$day|${live.morning}|${values.join(',')}|'
        '${live.byTonight.round()}|$blocks|${live.spent.round()}|'
        '$dayItems|$dayFix|$tomorrowDemand';
    if (_lastCapacityLeftSignature == signature) return;
    _lastCapacityLeftSignature = signature;
    try {
      await _channel.invokeMethod<void>('updateSnapshot', {
        'capacityLeftDay': day,
        'capacityLeftMorning': live.morning,
        'capacityLeftTimes': times,
        'capacityLeftValues': values,
        'capacityByTonight': live.byTonight.round(),
        'capacitySpent': live.spent.round(),
        'capacityBooked': live.booked.round(),
        'watchDayItems': dayItems,
        'watchDayFix': dayFix,
        'capacityTomorrowDemand': tomorrowDemand ?? -1,
        'capacityWrapUpAt': wrapUp?.millisecondsSinceEpoch ?? 0,
        // The Capacity Live Activity's timeline (AppDelegate.swift).
        'capacityBlocks': [
          for (final b in blocks)
            {
              'title': b.title,
              'startAt': b.start.millisecondsSinceEpoch,
              'endAt': b.end.millisecondsSinceEpoch,
              'level': b.level,
            },
        ],
      });
      unawaited(_scheduleCapacityPushes(path, blocks));
    } on MissingPluginException {
      // iOS builds only.
    } on PlatformException catch (error) {
      debugPrint('Capacity left update failed: ${error.message}');
    }
  }

  static CollectionReference<Map<String, dynamic>>? _liveActivities() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null
        ? null
        : FirebaseFirestore.instance
              .collection('users')
              .doc(uid)
              .collection('live_activities');
  }

  static bool? _capacityActivityEnabled;

  /// Settings' "Capacity on Lock Screen" switch (preferences
  /// .capacityLiveActivity, on unless false). Off ends the Live Activity and
  /// removes what the server holds for it.
  static Future<void> setCapacityActivityEnabled(bool enabled) async {
    if (!Platform.isIOS || _capacityActivityEnabled == enabled) return;
    final wasOn = _capacityActivityEnabled;
    _capacityActivityEnabled = enabled;
    try {
      await _channel.invokeMethod<void>('updateSnapshot', {
        'capacityActivityEnabled': enabled,
      });
      if (enabled) {
        // Sent again now that they count.
        _lastCapacityLeftSignature = null;
        _lastCapacityPlanSignature = null;
        if (wasOn == false) await _saveCapacityActivityTokens(_capacityTokens);
        return;
      }
      // Nothing to remove on a launch that finds it already off.
      if (wasOn == null) return;
      final docs = _liveActivities();
      await Future.wait([
        if (docs != null) docs.doc('capacity').delete(),
        if (docs != null) docs.doc('capacity_start').delete(),
      ]);
    } on MissingPluginException {
      // iOS builds only.
    } catch (error) {
      debugPrint('Capacity Live Activity switch not applied: $error');
    }
  }

  static String? _lastCapacityPlanSignature;

  /// Tomorrow's plan, for the server to start the Capacity Live Activity in
  /// the morning once that day's Capacity is ready, without the app being
  /// opened (startCapacityActivities in functions/capacity_activity.js).
  static Future<void> _publishCapacityPlan(CapacityPlan plan) async {
    if (!Platform.isIOS || _capacityActivityEnabled == false) return;
    final docs = _liveActivities();
    if (docs == null) return;
    final signature = '$plan';
    if (_lastCapacityPlanSignature == signature) return;
    _lastCapacityPlanSignature = signature;
    try {
      final fcmToken = await FirebaseMessaging.instance.getToken();
      if (fcmToken == null) return;
      final day = DateTime.parse(plan.day);
      DateTime at(int hour) => DateTime(day.year, day.month, day.day, hour);
      await docs.doc('capacity_start').set({
        'plan': {
          'day': plan.day,
          'demand': plan.demand,
          'blocks': [
            for (final b in plan.blocks)
              {
                'title': b.title,
                'startAt': Timestamp.fromDate(b.start),
                'endAt': Timestamp.fromDate(b.end),
                'level': b.level,
              },
          ],
          'drops': [
            for (final d in plan.drops)
              {'at': Timestamp.fromDate(d.at), 'booked': d.booked},
          ],
        },
        'fcmToken': fcmToken,
        // 7 to 11 AM that day, as the UTC hours the server's hourly run
        // looks for, and the offset it needs to know which day it is here.
        'startUtcHours': [for (var h = 7; h <= 11; h++) at(h).toUtc().hour],
        'utcOffsetMinutes': at(7).timeZoneOffset.inMinutes,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (error) {
      _lastCapacityPlanSignature = null;
      debugPrint('Capacity Live Activity plan not saved: $error');
    }
  }

  static bool _watchingCapacityTokens = false;
  static Map<String, String> _capacityTokens = const {};

  /// Saves the Live Activity's push tokens whenever iOS issues one: the one
  /// that lets the server start it, and each started activity's own, which
  /// arrives in the background when the server's push starts it. Asks
  /// native and waits for its answer, again and again; runs for the app's
  /// life, from main().
  static Future<void> watchCapacityActivityTokens() async {
    if (!Platform.isIOS || _watchingCapacityTokens) return;
    _watchingCapacityTokens = true;
    var seen = '';
    try {
      while (true) {
        final tokens = await _channel.invokeMapMethod<String, String>(
          'capacityActivityTokens',
          seen,
        );
        if (tokens == null) return;
        seen = tokens['signature'] ?? '';
        _capacityTokens = tokens;
        await _saveCapacityActivityTokens(tokens);
      }
    } on MissingPluginException {
      // iOS builds only.
    } catch (error) {
      debugPrint('Capacity Live Activity tokens not watched: $error');
    } finally {
      _watchingCapacityTokens = false;
    }
  }

  static Future<void> _saveCapacityActivityTokens(
    Map<String, String> tokens,
  ) async {
    if (_capacityActivityEnabled == false) return;
    try {
      // A background launch can get here before sign-in is restored.
      if (FirebaseAuth.instance.currentUser == null) {
        await FirebaseAuth.instance.authStateChanges().first.timeout(
          const Duration(seconds: 10),
        );
      }
      final docs = _liveActivities();
      if (docs == null) return;
      final start = tokens['start'];
      final activity = tokens['activity'];
      final fcmToken = activity == null
          ? null
          : await FirebaseMessaging.instance.getToken();
      await Future.wait([
        if (start != null)
          docs.doc('capacity_start').set({
            'startToken': start,
          }, SetOptions(merge: true)),
        // The schedule the server wrote when it started the activity is
        // waiting for this.
        if (activity != null && fcmToken != null)
          docs.doc('capacity').set({
            'token': activity,
            'fcmToken': fcmToken,
          }, SetOptions(merge: true)),
      ]);
    } catch (error) {
      debugPrint('Capacity Live Activity tokens not saved: $error');
    }
  }

  /// Hands the server the rest of today's steps, so it keeps the Capacity
  /// Live Activity current while the app is closed
  /// (functions/capacity_activity.js). The activity's own state goes along
  /// as iOS encoded it; the server only changes what's left in it.
  static Future<void> _scheduleCapacityPushes(
    List<({DateTime at, double left})> path,
    List<CapacityBlock> blocks,
  ) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final info = await _channel.invokeMapMethod<String, String>(
        'capacityActivityPush',
      );
      if (info == null) return;
      final fcmToken = await FirebaseMessaging.instance.getToken();
      if (fcmToken == null) return;
      final steps = capacityPushSteps(path, blocks, DateTime.now());
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('live_activities')
          .doc('capacity')
          .set({
            'token': info['token'],
            'fcmToken': fcmToken,
            'state': info['state'],
            'steps': [
              for (final s in steps)
                {'at': Timestamp.fromDate(s.at), 'left': s.left},
            ],
            // What the server looks for each minute; null once it's done.
            'nextAt': steps.isEmpty ? null : Timestamp.fromDate(steps.first.at),
            'updatedAt': FieldValue.serverTimestamp(),
          });
      // Today's is running: the server doesn't start another.
      await _liveActivities()?.doc('capacity_start').set({
        'startedDay': DateFormat('yyyy-MM-dd').format(DateTime.now()),
      }, SetOptions(merge: true));
    } on MissingPluginException {
      // iOS builds only.
    } catch (error) {
      debugPrint('Capacity Live Activity pushes not scheduled: $error');
    }
  }

  static String? _lastMeetingsSignature;

  static Future<void> _publishDemand(
    double demand,
    String headline,
    bool tomorrow,
  ) async {
    if (!Platform.isIOS) return;
    // Tomorrow's Demand (in the evening) isn't today's: Siri leaves it out.
    final value = tomorrow ? -1 : demand.round().clamp(0, 100);
    final signature = '$value|$headline|${DateTime.now().hour}';
    if (_lastDemandSignature == signature) return;
    _lastDemandSignature = signature;
    try {
      await _channel.invokeMethod<void>('updateSnapshot', {
        'siriDemand': value,
        'siriDemandHeadline': tomorrow ? '' : headline,
        'siriDemandAt': DateTime.now().millisecondsSinceEpoch,
      });
    } on MissingPluginException {
      // iOS builds only.
    } on PlatformException catch (error) {
      debugPrint('Siri Demand update failed: ${error.message}');
    }
  }

  static Future<void> _publishMeetings(
    List<({String title, DateTime start, bool high, String lift})> meetings,
  ) async {
    if (!Platform.isIOS) return;
    final values = [
      for (final m in meetings)
        {
          'title': m.title,
          'startAt': m.start.millisecondsSinceEpoch,
          'high': m.high,
          'lift': m.lift,
        },
    ];
    final signature = values.toString();
    if (_lastMeetingsSignature == signature) return;
    _lastMeetingsSignature = signature;
    try {
      await _channel.invokeMethod<void>('updateSnapshot', {
        'siriMeetingPatterns': values,
      });
    } on MissingPluginException {
      // iOS builds only.
    } on PlatformException catch (error) {
      debugPrint('Siri meetings update failed: ${error.message}');
    }
  }

  static Future<void> configureLaunchHandler(
    Future<bool> Function(String destination) onWidgetLaunch,
  ) async {
    if (!Platform.isIOS) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'watchAction') {
        await syncWatchActions();
        return true;
      }
      if (call.method != 'widgetTapped') return false;
      final destination = call.arguments as String?;
      if (destination == null) return false;
      return onWidgetLaunch(destination);
    });

    try {
      final destination = await _channel.invokeMethod<String>(
        'consumeWidgetLaunch',
      );
      if (destination != null && await onWidgetLaunch(destination)) {
        await _channel.invokeMethod<void>('completeWidgetLaunch', destination);
      }
    } on MissingPluginException {
      // Expected until the native widget-enabled build has been installed.
    } on PlatformException catch (error) {
      debugPrint('Home widget launch could not be consumed: $error');
    }
  }

  static void clearLaunchHandler() {
    if (!Platform.isIOS) return;
    _channel.setMethodCallHandler(null);
  }

  static bool _syncingMood = false;
  static bool _syncingActions = false;

  /// Saves what was done on the Apple Watch (AppDelegate queues it from
  /// WatchSnapshotBridge): finished resets, energy check-ins and priorities
  /// ticked off. An action leaves the queue only once it is saved.
  static Future<void> syncWatchActions() async {
    if (!Platform.isIOS || _syncingActions) return;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    _syncingActions = true;
    try {
      final raw =
          await _channel.invokeListMethod<Object?>('pendingWatchActions') ??
          const [];
      for (final action in pendingWatchActions(user.uid, raw)) {
        switch (action.kind) {
          case 'reset':
            await MetricsService.saveWatchReset(action);
          case 'checkIn':
            final score = action.score!;
            await MetricsService.saveMoodCheckIn(
              MetricsService.moodLabelForScore(score),
              moodScore: score,
              occurredAt: action.at,
              source: 'watch',
            );
          case 'taskDone':
            await DailyPriorityService.completeById(
              DateTime.parse(action.day!),
              action.priorityId!,
            );
          case 'movePriority':
            // "Move it" on the Watch: the open priority goes to the next day.
            final day = DateTime.parse(action.day!);
            final priority = (await DailyPriorityService.forDay(
              day,
            )).where((p) => p.id == action.priorityId).firstOrNull;
            if (priority != null && !priority.completed) {
              await DailyPriorityService.moveToDay(
                priority,
                DateTime(day.year, day.month, day.day + 1),
              );
            }
          case 'workout':
            final workout = action.workout!;
            // One id per watch workout, so a replay of the queue is a no-op.
            final id = 'watch-${workout.startedAt.millisecondsSinceEpoch}';
            if (!await WorkoutService.exists(id)) {
              await WorkoutService.save(
                id: id,
                startedAt: workout.startedAt,
                completedAt: workout.endedAt,
                durationSeconds: workout.seconds,
                exercises: workout.exercises,
                customName: workout.name,
              );
              watchWorkoutSaved.value++;
            }
        }
        await _channel.invokeMethod<void>('removeWatchActions', [action.id]);
      }
    } on MissingPluginException {
      // The native side is available after installing an iOS build.
    } catch (error) {
      debugPrint('Watch actions could not be saved: $error');
    } finally {
      _syncingActions = false;
    }
  }

  /// Saves mood check-ins tapped on the Mood widget, then refreshes the
  /// widget. Each tap keeps the time it was made, so one saved later still
  /// counts from then. A tap is removed from the queue only once it is saved;
  /// saving the same tap twice adds no duplicate entry.
  static Future<void> syncMoodWidget() async {
    if (!Platform.isIOS || _syncingMood) return;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    _syncingMood = true;
    try {
      final raw =
          await _channel.invokeListMethod<Object?>('pendingMoodCheckIns') ??
          const [];
      final queued = pendingMoodCheckIns(user.uid, raw);
      for (final checkIn in queued) {
        await MetricsService.saveMoodCheckIn(
          checkIn.label,
          moodScore: checkIn.score,
          occurredAt: checkIn.at,
          source: 'widget',
        );
        await _channel.invokeMethod<void>('removeMoodCheckIns', [checkIn.id]);
      }
      // Saving a check-in already refreshes the widget.
      if (queued.isEmpty) await publishMoodSnapshot(onlyIfStale: true);
    } on MissingPluginException {
      // The native widget is available after installing an iOS build.
    } on PlatformException catch (error) {
      debugPrint('Mood widget sync failed: ${error.message}');
    } catch (error) {
      debugPrint('Mood widget check-ins could not be saved: $error');
    } finally {
      _syncingMood = false;
    }
  }

  /// Tells the Mood widget who is signed in, how many check-ins today has
  /// and the latest one. One read rather than a listener: day documents
  /// carry large heart-rate arrays, and a listener re-sends the whole day on
  /// every health write. [onlyIfStale] (on resume) skips the read when
  /// [moodSnapshotCurrent].
  static Future<void> publishMoodSnapshot({bool onlyIfStale = false}) async {
    if (!Platform.isIOS) return;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final generation = _accountGeneration;
    final now = DateTime.now();
    final today = localDayKey(now);
    if (onlyIfStale &&
        moodSnapshotCurrent(
          _moodPublished,
          uid: user.uid,
          day: today,
          now: now,
        )) {
      return;
    }
    try {
      final day = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('metrics_daily')
          .doc(today)
          .get();
      if (generation != _accountGeneration) return;
      await _channel.invokeMethod<void>('updateSnapshot', {
        'moodAccount': user.uid,
        'moodDay': today,
        ...moodWidgetValues(day.data()?['mood']),
      });
      _moodPublished = (uid: user.uid, day: today, at: now);
    } on MissingPluginException {
      // The native widget is available after installing an iOS build.
    } catch (error) {
      debugPrint('Mood widget update failed: $error');
    }
  }

  static Future<void> clearAccountSnapshot() async {
    _accountGeneration++;
    _priorityScope = null;
    await _prioritySubscription?.cancel();
    _prioritySubscription = null;
    _capacityScope = null;
    await _capacitySubscription?.cancel();
    _capacitySubscription = null;
    _watchWorkoutsScope = null;
    for (final subscription in _watchWorkoutSubscriptions) {
      await subscription.cancel();
    }
    _watchWorkoutSubscriptions.clear();
    _lastSignature = null;
    _lastCalendarSignature = null;
    _lastDemandSignature = null;
    _lastCapacityLeftSignature = null;
    _lastMeetingsSignature = null;
    _lastCalendarRefresh = null;
    _moodPublished = null;
    _siriUid = null;
    _siriGeneration = null;
    if (!Platform.isIOS) return;
    try {
      await _channel.invokeMethod<void>('updateSnapshot', {
        'siriSchemaVersion': 0,
        'siriAccountGeneration': '',
        'siriPublishedAt': 0,
        'siriDataDay': '',
        'stressScore': 0,
        'siriStressScore': -1,
        'stressUpdatedAt': 0,
        'stressDrivers': <String>[],
        ...capacityWidgetValues(null, null),
        ...siriScoreValues(null, null),
        'siriDemand': -1,
        'siriDemandHeadline': '',
        'siriDemandAt': 0,
        'capacityLeftDay': '',
        'capacityLeftTimes': <int>[],
        'capacityLeftValues': <int>[],
        'watchDayItems': <Map<String, Object>>[],
        'watchDayFix': <String, Object>{},
        'capacityBlocks': <Map<String, Object>>[],
        'watchWorkouts': <Map<String, Object>>[],
        'siriMeetingPatterns': <Map<String, Object>>[],
        'steps': 0,
        'stepsGoal': 0,
        'activeCalories': 0,
        'activeCaloriesGoal': 0,
        'exerciseMinutes': 0,
        'exerciseGoal': 0,
        'heartRateLatest': 0,
        'siriHeartRateLatest': -1,
        'heartRateLatestAt': 0,
        'heartRateAverage': 0,
        'siriHeartRateAverage': -1,
        'heartRateMinimum': 0,
        'siriHeartRateMinimum': -1,
        'heartRateMaximum': 0,
        'siriHeartRateMaximum': -1,
        'sleepHours': 0,
        'siriSleepHours': -1,
        'sleepUpdatedAt': 0,
        'sleepStages': <String>[],
        'calendarEvents': <Map<String, Object>>[],
        'siriCalendarEvents': <Map<String, Object>>[],
        'calendarWeekUpdatedAt': 0,
        'dashboardEvents': <Map<String, Object>>[],
        'dashboardPriorities': <Map<String, Object>>[],
        'dashboardPrioritiesDay': '',
        'dashboardMetricsDay': '',
        'dashboardName': '',
        'dashboardHasStress': false,
        'dashboardMetricsUpdatedAt': 0,
        'dashboardCalendarConnected': false,
        // Signed out: the Mood widget stops taking check-ins.
        'moodAccount': '',
        'moodDay': '',
        'moodTodayCount': 0,
        'moodLastScore': -1,
        'moodLastAt': 0,
      });
    } on MissingPluginException {
      // The native widget is available after installing an iOS build.
    } on PlatformException catch (error) {
      debugPrint('Home widget account cleanup failed: ${error.message}');
    }
  }

  static Future<void> publish({
    required double? stressScore,
    required int steps,
    required int activeCalories,
    required int exerciseMinutes,
    required ActivityGoals goals,
    int? latestHeartRate,
    DateTime? latestHeartRateAt,
    double? averageHeartRate,
    double? minimumHeartRate,
    double? maximumHeartRate,
    double? sleepHours,
    DateTime? sleepUpdatedAt,
    List<String> sleepStages = const [],
    DateTime? stressUpdatedAt,
    List<String> stressDrivers = const [],
  }) async {
    if (!Platform.isIOS) return;
    DeskGlance.stress.value = stressScore;
    _watchWidgetPriorities();
    _watchCapacity();
    _watchWorkoutTemplates();
    unawaited(refreshCalendarSnapshot());
    if (_publishing) return;
    _publishing = true;
    final generation = _accountGeneration;

    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        await clearAccountSnapshot();
        return;
      }

      final values = <String, Object>{
        'siriSchemaVersion': siriSnapshotSchemaVersion,
        'siriAccountGeneration': _siriGenerationFor(user.uid),
        'siriPublishedAt': DateTime.now().millisecondsSinceEpoch,
        'siriDataDay': DateFormat('yyyy-MM-dd').format(DateTime.now()),
        'dashboardName': user.displayName?.trim().split(' ').first ?? '',
        'dashboardMetricsDay': DateFormat('yyyy-MM-dd').format(DateTime.now()),
        'dashboardHasStress': stressScore != null,
        'stressScore': stressScore?.round().clamp(0, 100) ?? 0,
        'siriStressScore': stressScore?.round().clamp(0, 100) ?? -1,
        'stressUpdatedAt': stressUpdatedAt?.millisecondsSinceEpoch ?? 0,
        'stressDrivers': stressDrivers,
        'steps': steps,
        'stepsGoal': goals.steps,
        'activeCalories': activeCalories,
        'activeCaloriesGoal': goals.activeCalories,
        'exerciseMinutes': exerciseMinutes,
        'exerciseGoal': goals.exerciseMinutes,
        'heartRateLatest': latestHeartRate ?? 0,
        'siriHeartRateLatest': latestHeartRate ?? -1,
        'heartRateLatestAt': latestHeartRateAt?.millisecondsSinceEpoch ?? 0,
        'heartRateAverage': averageHeartRate ?? 0,
        'siriHeartRateAverage': averageHeartRate ?? -1,
        'heartRateMinimum': minimumHeartRate ?? 0,
        'siriHeartRateMinimum': minimumHeartRate ?? -1,
        'heartRateMaximum': maximumHeartRate ?? 0,
        'siriHeartRateMaximum': maximumHeartRate ?? -1,
        'sleepHours': sleepHours ?? 0,
        'siriSleepHours': sleepHours ?? -1,
        'sleepUpdatedAt': sleepUpdatedAt?.millisecondsSinceEpoch ?? 0,
        'sleepStages': sleepStages,
      };
      final signature = values.entries
          .where((entry) => entry.key != 'siriPublishedAt')
          .map((entry) => '${entry.key}:${entry.value}')
          .join('|');
      if (_lastSignature == signature) return;
      if (generation != _accountGeneration) return;
      _lastSignature = signature;

      // Stamped after the signature so an unchanged snapshot is still skipped.
      await _channel.invokeMethod<void>('updateSnapshot', {
        ...values,
        'dashboardMetricsUpdatedAt': DateTime.now().millisecondsSinceEpoch,
      });
    } on MissingPluginException {
      // Widgets are an iOS-only enhancement; Android and tests can ignore it.
    } on PlatformException catch (error) {
      debugPrint('Home widget update failed: ${error.message}');
    } catch (error) {
      debugPrint('Home widget snapshot failed: $error');
    } finally {
      _publishing = false;
    }
  }

  static Future<void> refreshCalendarSnapshot({bool force = false}) async {
    if (!Platform.isIOS || _publishingCalendar) return;
    final now = DateTime.now();
    if (!force &&
        _lastCalendarRefresh != null &&
        now.difference(_lastCalendarRefresh!) < const Duration(minutes: 15)) {
      return;
    }

    _publishingCalendar = true;
    final generation = _accountGeneration;
    _lastCalendarRefresh = now;
    try {
      final monday = DateTime(
        now.year,
        now.month,
        now.day,
      ).subtract(Duration(days: now.weekday - 1));
      // On Sunday the widgets' "tomorrow" is next Monday, so fetch one extra
      // day. Other days keep the exact week range the calendar screens cache.
      final end = monday.add(
        Duration(days: now.weekday == DateTime.sunday ? 8 : 7),
      );
      final events = await CalendarService.getEventsBetween(monday, end);
      if (generation != _accountGeneration) return;
      await publishCalendarEvents(events);
    } catch (error) {
      debugPrint('Calendar widget refresh failed: $error');
    } finally {
      _publishingCalendar = false;
    }
  }

  /// Google and Outlook events, as CalendarService merges them.
  static Future<void> publishCalendarEvents(List<gcal.Event> calendar) async {
    if (!Platform.isIOS) return;

    final events = <Map<String, Object>>[];
    for (final event in calendar) {
      if (event.status == 'cancelled') continue;
      final DateTime? timedStart = event.start?.dateTime?.toLocal();
      final DateTime? allDayStart = event.start?.date?.toLocal();
      final start = timedStart ?? allDayStart;
      if (start == null) continue;
      final DateTime? timedEnd = event.end?.dateTime?.toLocal();
      final DateTime? allDayEnd = event.end?.date?.toLocal();
      final end = timedEnd ?? allDayEnd ?? start.add(const Duration(hours: 1));
      final title = event.summary?.trim();
      events.add(
        _calendarEventMap(
          title: title?.isNotEmpty == true ? title! : 'Calendar event',
          start: start,
          end: end,
          isAllDay: timedStart == null,
        ),
      );
    }

    events.sort((a, b) => (a['startAt'] as int).compareTo(b['startAt'] as int));

    final seen = <String>{};
    final compactEvents = <Map<String, Object>>[];
    // No per-day cap: the widget hides finished events, so it needs the later
    // ones too.
    for (final event in events) {
      final signature = '${event['title']}|${event['startAt']}';
      if (seen.add(signature)) compactEvents.add(event);
    }

    DeskGlance.events.value = [
      for (final e in compactEvents)
        if (e['isAllDay'] != true)
          (
            title: e['title'] as String,
            start: DateTime.fromMillisecondsSinceEpoch(e['startAt'] as int),
            end: DateTime.fromMillisecondsSinceEpoch(e['endAt'] as int),
          ),
    ];
    final signature = compactEvents
        .map(
          (event) =>
              '${event['title']}:${event['startAt']}:${event['endAt']}:${event['kind']}',
        )
        .join('|');
    try {
      final generation = _accountGeneration;
      final connected =
          CalendarService.connectionNotifier.value ||
          await OutlookCalendarService.isSignedIn();
      if (generation != _accountGeneration) return;
      final dashboardSignature =
          '$signature|${events.toString()}|$connected|${DateFormat('yyyy-MM-dd').format(DateTime.now())}';
      if (_lastCalendarSignature == dashboardSignature) return;
      await _channel.invokeMethod<void>('updateSnapshot', {
        'calendarEvents': compactEvents,
        'siriCalendarEvents': compactEvents.take(100).toList(growable: false),
        'dashboardEvents': events,
        'dashboardCalendarConnected': connected,
        'calendarWeekUpdatedAt': DateTime.now().millisecondsSinceEpoch,
      });
      if (generation == _accountGeneration) {
        _lastCalendarSignature = dashboardSignature;
      }
    } on MissingPluginException {
      // The native calendar widget is available after installing an iOS build.
    } on PlatformException catch (error) {
      debugPrint('Calendar widget update failed: ${error.message}');
    }
  }

  static Map<String, Object> _calendarEventMap({
    required String title,
    required DateTime start,
    required DateTime end,
    required bool isAllDay,
  }) {
    return <String, Object>{
      'title': title,
      'startAt': start.millisecondsSinceEpoch,
      'endAt': end.millisecondsSinceEpoch,
      'isAllDay': isAllDay,
      'kind': _calendarEventKind(title),
    };
  }

  static String _calendarEventKind(String title) {
    final normalized = title.toLowerCase();
    if (RegExp(r'run|jog|walk|hike').hasMatch(normalized)) return 'running';
    if (RegExp(
      r'workout|gym|strength|lift|yoga|pilates|cycling|swim',
    ).hasMatch(normalized)) {
      return 'fitness';
    }
    if (RegExp(
      r'soccer|basketball|football|hockey|tennis|pickleball|volleyball|baseball|golf|rugby|boxing|badminton|ski|lacrosse|squash',
    ).hasMatch(normalized)) {
      return 'sport';
    }
    return 'calendar';
  }
}

/// Siri's training load and sleep need, from the same documents: training
/// load is calculated each morning, so yesterday's stands in until today's.
Map<String, Object> siriScoreValues(
  Map<String, dynamic>? today,
  Map<String, dynamic>? yesterday,
) {
  final load =
      TrainingLoadView.fromMap(today?['trainingLoad'], 'today') ??
      (today?['trainingLoad'] == null
          ? TrainingLoadView.fromMap(yesterday?['trainingLoad'], 'yesterday')
          : null);
  final need = ((today?['capacity'] as Map?)?['sleepNeed'] as num?)?.toDouble();
  return {
    'siriTrainingState': load?.state ?? '',
    'siriTrainingRatio': load?.ratio ?? -1,
    'siriTrainingHardDays': load?.hardDays ?? -1,
    'siriSleepNeed': need ?? -1,
  };
}

/// Siri's copy of My Day's Demand and headline, so "How's my day?" says
/// what My Day says.
Future<void> publishSiriDemand({
  required double demand,
  required String headline,
  required bool tomorrow,
}) => HomeWidgetService._publishDemand(demand, headline, tomorrow);

/// My Day's live Capacity, for the Capacity widget, the Watch and Siri, and
/// today's timed plan ([capacityBlocks]) for the Live Activity.
Future<void> publishCapacityLeft(
  CapacityLeft live,
  List<({DateTime at, double left})> path,
  List<CapacityBlock> blocks, {
  List<Map<String, Object>> dayItems = const [],
  Map<String, Object> dayFix = const {},
  int? tomorrowDemand,
  DateTime? wrapUp,
}) => HomeWidgetService._publishCapacityLeft(
  live,
  path,
  blocks,
  dayItems: dayItems,
  dayFix: dayFix,
  tomorrowDemand: tomorrowDemand,
  wrapUp: wrapUp,
);

/// Tomorrow's plan, for the server to start the Capacity Live Activity in
/// the morning.
Future<void> publishCapacityPlan(CapacityPlan plan) =>
    HomeWidgetService._publishCapacityPlan(plan);

/// Today's meetings with a heart-rate pattern, for Siri.
Future<void> publishSiriMeetings(
  List<({String title, DateTime start, bool high, String lift})> meetings,
) => HomeWidgetService._publishMeetings(meetings);

/// What the Capacity widget shows, from today's and yesterday's
/// `scores_daily` documents: the score and its label, the change from
/// yesterday (same formula version, and only once today's isn't waiting
/// for sleep), and a note while it's provisional.
Map<String, Object> capacityWidgetValues(
  Map<String, dynamic>? today,
  Map<String, dynamic>? yesterday,
) {
  final capacity = today?['capacity'];
  if (capacity is! Map || capacity['score'] is! num) {
    return {
      'dashboardHasCapacity': false,
      'capacityScore': 0,
      'capacityDelta': 0,
      'capacityLabel': '',
      'capacityNote': '',
    };
  }
  final score = (capacity['score'] as num).round();
  final provisional = capacity['provisional'] == true;
  final prior = yesterday?['capacity'];
  final parts = capacity['parts'];
  return {
    'dashboardHasCapacity': true,
    'capacityScore': score.clamp(0, 100),
    'capacityDelta':
        !provisional &&
            prior is Map &&
            prior['score'] is num &&
            prior['version'] == capacity['version']
        ? score - (prior['score'] as num).round()
        : 0,
    'capacityLabel': capacity['label'] is String ? capacity['label'] : '',
    'capacityNote': !provisional
        ? ''
        : parts is Map && parts['sleep'] == null && parts['body'] == null
        ? 'Based on your check-in'
        : 'Waiting for sleep',
  };
}
