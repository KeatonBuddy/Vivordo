import 'dart:math' as math;
import 'dart:async';
import 'package:provider/provider.dart';
import '../widgets/numeric_text.dart';
import '../widgets/visible_stream_builder.dart';
import '../src/services/metrics_repository.dart';
import '../src/utils/meeting_patterns.dart' show seriesKeyFor;
import '../widgets/calendar_event_summary_sheet.dart';
import '../widgets/duo_layout.dart';
import '../widgets/meeting_patterns_view.dart';
import '../widgets/finish_setup_card.dart';
import '../src/services/meeting_patterns_service.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'profile_screen.dart';
import 'package:vivordo_health/src/services/metrics_service.dart';
import 'package:vivordo_health/src/services/check_in_reminder.dart';
import 'package:vivordo_health/src/services/weekly_review_service.dart';
import 'package:vivordo_health/src/services/wind_down_reminder.dart';
import 'package:vivordo_health/src/services/stress_score_service.dart';
import 'package:vivordo_health/src/services/calendar_service.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:vivordo_health/src/services/notification_service.dart';
import 'package:vivordo_health/src/services/activity_goals_service.dart';
import 'package:vivordo_health/src/services/circle_profile_service.dart';
import 'package:vivordo_health/src/services/workout_service.dart';
import 'package:vivordo_health/src/services/daily_priority_service.dart';
import 'package:vivordo_health/src/utils/day_agenda.dart';
import 'package:vivordo_health/src/utils/day_effort.dart';
import 'package:vivordo_health/src/utils/server_capacity.dart';
import 'package:vivordo_health/src/utils/day_wrap_up.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import 'package:vivordo_health/widgets/morning_check_in_card.dart';
import 'package:vivordo_health/src/services/daily_tags_service.dart';
import 'package:vivordo_health/src/utils/home_day_load.dart';
import 'package:vivordo_health/src/utils/owned_stream_snapshot.dart';
import 'package:vivordo_health/widgets/add_calendar_event_sheet.dart';
import 'package:vivordo_health/widgets/add_priority_sheet.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';
import 'package:vivordo_health/widgets/plan_slot_sheet.dart';
import 'package:intl/intl.dart';
import 'package:vivordo_health/src/utils/latest_heart_rate.dart';
import 'package:vivordo_health/src/utils/energy_factors.dart';
import 'package:vivordo_health/src/utils/energy_fit.dart';
import 'package:vivordo_health/src/utils/energy_forecast.dart';
import 'package:vivordo_health/src/utils/sleep_schedule.dart';
import 'package:vivordo_health/src/utils/home_metrics_summary.dart';
import 'package:vivordo_health/src/utils/home_stress_card_logic.dart';
import 'package:vivordo_health/widgets/energy_forecast_view.dart';
import 'sleep_preferences_screen.dart';
import 'package:vivordo_health/widgets/hourly_heart_insight_card.dart';
import 'package:vivordo_health/widgets/home_stress_card.dart';
import 'package:vivordo_health/src/services/home_widget_service.dart';
import 'package:vivordo_health/src/services/calendar_cognitive_load_service.dart';
import 'package:vivordo_health/src/utils/activity_source.dart';
import 'package:vivordo_health/src/utils/score_breakdown.dart';
import 'package:vivordo_health/widgets/daily_brief_card.dart' show BriefTone;
import 'package:vivordo_health/widgets/score_breakdown_sheet.dart';
import 'package:vivordo_health/widgets/score_history.dart';
import 'circle_screen.dart';
import 'heart_rate_detail_screen.dart';
import 'sleep_detail_screen.dart';
import 'steps_detail_screen.dart';
import 'stress_detail_screen.dart';

/// Up to three overlapping avatars. An entry without an initial is an
/// invite placeholder.
class _AvatarStack extends StatelessWidget {
  const _AvatarStack(this.people);

  final List<({String? initial, String? photoUrl})> people;

  static const _size = 32.0;
  static const _step = 22.0;
  static const _tints = [
    (Color(0xFFE4E0FF), Color(0xFF6B5CE7)),
    (Color(0xFFDCF7EB), Color(0xFF16A874)),
    (Color(0xFFFFE7CE), Color(0xFFF28A18)),
  ];

  @override
  Widget build(BuildContext context) => SizedBox(
    width: _size + (people.length - 1) * _step,
    height: _size,
    child: Stack(
      children: [
        for (var i = 0; i < people.length; i++)
          Positioned(left: i * _step, child: _avatar(context, i)),
      ],
    ),
  );

  Widget _avatar(BuildContext context, int index) {
    final person = people[index];
    final (background, foreground) = _tints[index % _tints.length];
    final initial = person.initial;
    final fallback = initial != null
        ? Text(
            initial,
            style: TextStyle(
              color: foreground,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          )
        : Icon(CupertinoIcons.person_badge_plus, color: foreground, size: 15);
    final photoUrl = person.photoUrl;
    return Container(
      width: _size,
      height: _size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background,
        shape: BoxShape.circle,
        border: Border.all(color: context.vivordoColors.card, width: 2),
      ),
      child: photoUrl?.isNotEmpty == true
          ? ClipOval(
              child: Image.network(
                photoUrl!,
                width: _size,
                height: _size,
                fit: BoxFit.cover,
                cacheWidth: 96,
                cacheHeight: 96,
                errorBuilder: (_, _, _) => fallback,
              ),
            )
          : fallback,
    );
  }
}

class _HomeCircleProfileButton extends StatelessWidget {
  const _HomeCircleProfileButton({required this.profile, required this.onTap});

  final CircleProfile? profile;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final username = profile?.username.trim() ?? '';
    final photoUrl = profile?.photoUrl;
    final fallback = username.isNotEmpty
        ? Text(
            username[0].toUpperCase(),
            // A fixed 46pt avatar, like Circle's: the letter doesn't grow.
            textScaler: TextScaler.noScaling,
            style: const TextStyle(
              color: _HomeScreenState.accentPurple,
              fontSize: 17,
              fontWeight: FontWeight.w900,
            ),
          )
        : const Icon(
            CupertinoIcons.person_fill,
            color: _HomeScreenState.accentPurple,
            size: 22,
          );

    return Tooltip(
      message: 'Circle profile',
      child: Material(
        color: context.vivordoColors.card,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 46,
            height: 46,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 12,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            padding: const EdgeInsets.all(3),
            child: ClipOval(
              child: photoUrl?.isNotEmpty == true
                  ? Image.network(
                      photoUrl!,
                      fit: BoxFit.cover,
                      cacheWidth: 120,
                      cacheHeight: 120,
                      errorBuilder: (_, _, _) => Center(child: fallback),
                    )
                  : ColoredBox(
                      color: _HomeScreenState.accentPurple.withValues(
                        alpha: .12,
                      ),
                      child: Center(child: fallback),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  final VoidCallback? onScanTap;
  final VoidCallback? onFitnessTap;
  final VoidCallback? onMyDayTap;
  final bool revealStress;
  final bool isActive;

  /// Spotlight targets for the Home tour.
  final Key? rightNowKey;
  final Key? vitalsKey;
  final Key? circleKey;
  final Key? yourDayKey;
  final Key? insightsKey;
  const HomeScreen({
    super.key,
    this.onScanTap,
    this.onFitnessTap,
    this.onMyDayTap,
    this.revealStress = true,
    this.isActive = true,
    this.rightNowKey,
    this.vitalsKey,
    this.circleKey,
    this.yourDayKey,
    this.insightsKey,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();

  /// Set by the Mood widget: Home opens the mood check-in when it next
  /// shows, or now if it's open.
  static final moodCheckInRequested = ValueNotifier<bool>(false);
}

class _HomeWidgetSnapshot {
  const _HomeWidgetSnapshot({
    required this.stressScore,
    required this.steps,
    required this.activeCalories,
    required this.exerciseMinutes,
    required this.goals,
    required this.latestHeartRate,
    required this.averageHeartRate,
    required this.minimumHeartRate,
    required this.maximumHeartRate,
    required this.sleepHours,
    required this.sleepUpdatedAt,
    required this.sleepStages,
    required this.stressUpdatedAt,
    required this.stressDrivers,
  });

  final double? stressScore;
  final int steps;
  final int activeCalories;
  final int exerciseMinutes;
  final ActivityGoals goals;
  final LatestHeartRateReading? latestHeartRate;
  final double? averageHeartRate;
  final double? minimumHeartRate;
  final double? maximumHeartRate;
  final double? sleepHours;
  final DateTime? sleepUpdatedAt;
  final List<String> sleepStages;
  final DateTime? stressUpdatedAt;
  final List<String> stressDrivers;

  String get signature => <Object?>[
    stressScore?.round(),
    steps,
    activeCalories,
    exerciseMinutes,
    goals.steps,
    goals.activeCalories,
    goals.exerciseMinutes,
    latestHeartRate?.bpm,
    latestHeartRate?.timestamp?.millisecondsSinceEpoch,
    averageHeartRate,
    minimumHeartRate,
    maximumHeartRate,
    sleepHours,
    sleepUpdatedAt?.millisecondsSinceEpoch,
    sleepStages.join(','),
    stressUpdatedAt?.millisecondsSinceEpoch,
    stressDrivers.join(','),
  ].join('|');
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _hourlyHeartKey = GlobalKey<HourlyHeartInsightCardState>();

  /// Opened for the Mood widget: the morning check-in pop-up stays away.
  bool _openedForMoodCheckIn = false;

  void _openRequestedMoodCheckIn() {
    if (!HomeScreen.moodCheckInRequested.value) return;
    HomeScreen.moodCheckInRequested.value = false;
    _openedForMoodCheckIn = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_showMoodCheck());
    });
  }

  String _currentMood = 'Good';
  double _currentMoodScore = 75;
  String? _pendingMoodSync;
  double? _pendingMoodScoreSync;

  /// Today's steps per clock hour (`steps.byHour`), for Capacity left.
  List<Object?>? _todayStepsByHour;
  bool _isSavingMood = false;
  // _messageCopied removed — smart message card replaced with calendar

  // Single stream for today's unified metrics doc
  late Stream<MetricWindow> _todayStream;
  late Stream<MetricWindow> _latestScanStream;
  late final Stream<CircleProfile?> _circleProfileStream;
  // Friends is a single-listen stream, so these reconnect from a factory.
  final _friendsSnapshot = OwnedStreamSnapshot<List<CircleProfile>>();
  final _engagementSnapshot = OwnedStreamSnapshot<CircleDailyEngagement>();
  final _prioritySnapshot = OwnedStreamSnapshot<List<DailyPriority>>();

  /// Local day and account the metric listeners above were built for.
  String? _streamsDayKey;
  String? _streamsUid;
  Timer? _dayRolloverTimer;

  /// Ticks once a minute while Home is on screen and the app is open, so the
  /// Effort card counts events as they happen; only that card listens.
  final _clock = ValueNotifier(DateTime.now());
  Timer? _clockTimer;
  bool _onScreen = false;
  bool _appOpen = true;
  HomeMetricsSummaryCache _metricsSummaryCache = HomeMetricsSummaryCache();
  Future<List<gcal.Event>>? _reachableWindowEventsFuture;
  DateTime? _reachableWindowEventsDate;
  Future<List<_ScoredReachableEvent>>? _reachableWindowScoresFuture;
  DateTime? _reachableWindowScoresDate;
  Future<List<_ScheduleEvent>?>? _scheduleEventsFuture;
  DateTime? _scheduleEventsDate;
  Future<_EffortContext>? _effortContextFuture;
  DateTime? _effortContextDate;
  Future<({int minutes, DateTime? first})?>? _tomorrowPlanFuture;
  DateTime? _tomorrowPlanDate;
  DateTime? _tomorrowPlanFailedAt;
  ActivityGoals _activityGoals = const ActivityGoals();
  StreamSubscription<ActivityGoals>? _activityGoalsSubscription;
  _HomeWidgetSnapshot? _latestHomeWidgetSnapshot;
  _HomeWidgetSnapshot? _queuedHomeWidgetSnapshot;
  String? _lastPublishedHomeWidgetSignature;
  String? _homeWidgetPublishInProgressSignature;
  bool _homeWidgetPublishScheduled = false;
  bool _homeWidgetPublishInProgress = false;

  static const Color accentPurple = VivordoTheme.brand;
  static const Color textGrey = Color(0xFF8E8E93);
  static const Color greenColor = Color(0xFF34C759);
  static const Color orangeColor = Color(0xFFFF9500);
  static const _heartRed = Color(0xFFFF3B30);
  static const _moodOrange = Color(0xFFF97316);
  static const _calorieOrange = Color(0xFFFB923C);
  static const _exerciseGreen = Color(0xFF34D399);

  @override
  void initState() {
    super.initState();
    // Fire-and-forget: compute BaaS stress score on every home screen load
    StressScoreService.computeAndSave().catchError((_) {});
    // Fire-and-forget: send any complete, mood-labelled days to the BaaS
    // validation/learning loop. No-op when nothing is pending, so it is safe
    // on every load. This is where yesterday's check-in actually gets
    // submitted — by now its day is closed and its metrics are complete.
    StressScoreService.submitPendingFeedback().catchError((_) {});
    WidgetsBinding.instance.addObserver(this);
    _connectMetricStreams();
    // Events added or moved anywhere (My Day, Vivordo AI) reload Your Day.
    CalendarService.eventsChanged.addListener(_refreshHomeCalendarCards);
    _openRequestedMoodCheckIn();
    HomeScreen.moodCheckInRequested.addListener(_openRequestedMoodCheckIn);
    _circleProfileStream = CircleProfileService.watchCurrentProfile();
    _friendsSnapshot.connectFactory(CircleProfileService.watchFriends);
    _activityGoalsSubscription = ActivityGoalsService.watch().listen(
      (goals) {
        if (mounted) setState(() => _activityGoals = goals);
        final snapshot = _latestHomeWidgetSnapshot;
        if (snapshot == null) return;
        _queueHomeWidgetPublish(
          _HomeWidgetSnapshot(
            stressScore: snapshot.stressScore,
            steps: snapshot.steps,
            activeCalories: snapshot.activeCalories,
            exerciseMinutes: snapshot.exerciseMinutes,
            goals: goals,
            latestHeartRate: snapshot.latestHeartRate,
            averageHeartRate: snapshot.averageHeartRate,
            minimumHeartRate: snapshot.minimumHeartRate,
            maximumHeartRate: snapshot.maximumHeartRate,
            sleepHours: snapshot.sleepHours,
            sleepUpdatedAt: snapshot.sleepUpdatedAt,
            sleepStages: snapshot.sleepStages,
            stressUpdatedAt: snapshot.stressUpdatedAt,
            stressDrivers: snapshot.stressDrivers,
          ),
        );
      },
      onError: (Object error) {
        debugPrint('Activity goals listener failed: $error');
      },
    );
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      final snapshot = _latestHomeWidgetSnapshot;
      if (snapshot != null) _queueHomeWidgetPublish(snapshot);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    _prioritySnapshot.setActive(active);
    _friendsSnapshot.setActive(active);
    _engagementSnapshot.setActive(active);
    if (active != _onScreen) {
      _onScreen = active;
      _updateClock();
    }
  }

  void _updateClock() {
    _clockTimer?.cancel();
    _clockTimer = null;
    if (!_onScreen || !_appOpen) return;
    _clock.value = DateTime.now();
    _clockTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _clock.value = DateTime.now(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HomeScreen.moodCheckInRequested.removeListener(_openRequestedMoodCheckIn);
    _sleepLive.dispose();
    CalendarService.eventsChanged.removeListener(_refreshHomeCalendarCards);
    _sleepRefreshTimer?.cancel();
    _prioritySnapshot.dispose();
    _friendsSnapshot.dispose();
    _engagementSnapshot.dispose();
    _dayRolloverTimer?.cancel();
    _clockTimer?.cancel();
    _clock.dispose();
    _activityGoalsSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The metrics window and today's document are both pinned to the local
    // day and account they were built for, so a day that turned over — or an
    // account that changed — while the app was away needs fresh queries.
    if (state == AppLifecycleState.resumed) _reconnectMetricStreamsIfStale();
    final open = state == AppLifecycleState.resumed;
    if (open != _appOpen) {
      _appOpen = open;
      _updateClock();
    }
  }

  /// Fires at the next local midnight so a session left open across the date
  /// change does not keep querying yesterday. Resume alone is not enough: an
  /// app sitting in the foreground, or on another tab, gets no lifecycle
  /// event at midnight.
  void _scheduleDayRollover() {
    _dayRolloverTimer?.cancel();
    _dayRolloverTimer = Timer(durationUntilNextLocalDay(DateTime.now()), () {
      _reconnectMetricStreamsIfStale();
      // Re-arm regardless: if the clock drifted and the day has not actually
      // turned over yet, the next timer covers the remainder.
      if (mounted) _scheduleDayRollover();
    });
  }

  void _reconnectMetricStreamsIfStale() {
    if (!mounted) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (_streamsDayKey == _todayPeriod() && _streamsUid == uid) return;
    setState(_connectMetricStreams);
  }

  /// Points both metric listeners at the current local day.
  ///
  /// The history listener carries a [kHomeMetricsWindowDays] window rather
  /// than every day the account has recorded, bounded by a range on the
  /// `YYYY-MM-DD` document ids.
  ///
  /// The repository uses ascending document IDs; derived values explicitly
  /// choose the latest measurement instead of depending on query order.
  void _connectMetricStreams() {
    final today = _todayPeriod();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    _streamsDayKey = today;
    _streamsUid = uid;
    _metricsSummaryCache = HomeMetricsSummaryCache();
    _scheduleDayRollover();
    final day = DateTime.now();
    _prioritySnapshot.connectFactory(() => DailyPriorityService.watch(day));
    // Today's engagement window is fixed when the query is built.
    _engagementSnapshot.connectFactory(
      CircleProfileService.watchTodayEngagement,
    );
    _todayStream = uid != null
        ? MetricsRepository.instance.watch(
            uid: uid,
            startDay: today,
            endDay: today,
            projection: MetricsProjection.homeToday,
          )
        : const Stream.empty();
    final now = DateTime.now();
    _latestScanStream = uid != null
        ? MetricsRepository.instance.watchHomeHistory(uid: uid, now: now)
        : const Stream.empty();
  }

  /// Derived Home values for [snapshot], reused across rebuilds that did not
  /// change the data, the local day, or the signed-in account.
  HomeMetricsSummary _metricsSummaryFor(MetricWindow? snapshot) {
    final now = DateTime.now();
    return _metricsSummaryCache.summarize(
      snapshotKey: snapshot?.days,
      dayKey: _todayPeriod(),
      uid: FirebaseAuth.instance.currentUser?.uid,
      now: now,
      days: () =>
          (snapshot?.days.entries ??
                  const <MapEntry<String, Map<String, dynamic>>>[])
              .map((doc) => MetricDayEntry(dayKey: doc.key, data: doc.value))
              .toList(growable: false),
    );
  }

  /// The day the check-in pop-up was last considered, so it's tried once.
  String? _checkInPopupDay;

  /// Last night's sleep as Home last saw it, so the pop-up's "recorded"
  /// hint appears if the sleep syncs while it's open.
  final _sleepLive = ValueNotifier<CheckInSleep?>(null);

  /// Last night's tags (DailyTagsService) for the check-in, and the night
  /// they belong to; loaded once a day while the check-in is due.
  Set<String> _lastNightTags = const {};
  String? _lastNightTagsDay;

  DateTime get _lastNight {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day - 1);
  }

  Future<Set<String>> _loadLastNightTags() async {
    final night = _lastNight;
    final key = localDayKey(night);
    if (_lastNightTagsDay == key) return _lastNightTags;
    _lastNightTagsDay = key;
    try {
      final tags = await DailyTagsService.load(night);
      if (mounted && _lastNightTagsDay == key) {
        setState(() => _lastNightTags = tags);
      }
    } catch (_) {
      // The chips start empty; a tap still saves.
    }
    return _lastNightTags;
  }

  void _saveLastNightTags(Set<String> tags) {
    if (mounted) setState(() => _lastNightTags = tags);
    unawaited(
      DailyTagsService.save(
        _lastNight,
        tags,
      ).catchError((Object e) => debugPrint('Save tags failed: $e')),
    );
  }

  /// Rating sleep with the tags in view also records "nothing last night"
  /// when none are tagged, which the comparisons need.
  void _answerSleep(String label) {
    _saveCheckIn({'sleep': sleepCheckInScores[label]!});
    _saveLastNightTags(_lastNightTags);
  }

  /// The check-in sheet with today's answers so far and last night's tags:
  /// true when both got answered, false for "Not today", null when swiped
  /// away.
  Future<bool?> _openCheckIn(Map checkIn) async {
    final tags = await _loadLastNightTags();
    if (!mounted) return null;
    final feel = checkIn['feel'];
    final sleep = checkIn['sleep'];
    return showMorningCheckInSheet(
      context,
      feel: feel is num ? MetricsService.moodLabelForScore(feel) : null,
      sleep: sleep is num
          ? sleepCheckInScores.entries
                .where((e) => e.value == sleep)
                .firstOrNull
                ?.key
          : null,
      sleepRecord: _sleepLive,
      tags: tags,
      onFeel: (label) => _saveCheckIn({
        'feel': MetricsService.moodScoreForLabel(label),
      }, mood: label),
      onSleep: _answerSleep,
      onSleepTimes: _saveManualSleep,
      onTags: _saveLastNightTags,
    );
  }

  /// The check-in as a sheet on the first morning open (checkInPopupDue).
  /// Only over Home itself: not when another screen, sheet or dialog (an
  /// achievement, a notification's destination) is showing. Answers save
  /// as they're tapped; the row stays for anything left unanswered.
  void _maybeShowCheckInPopup(Map? checkIn, double? sleepHours) {
    final now = DateTime.now();
    final day = localDayKey(now);
    if (_checkInPopupDay == day ||
        _openedForMoodCheckIn ||
        !widget.isActive ||
        !checkInPopupDue(checkIn, now, 0)) {
      return;
    }
    _checkInPopupDay = day;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Let start-up pop-ups (achievements, What's New) go first.
      await Future<void>.delayed(const Duration(milliseconds: 900));
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (!mounted || uid == null || !widget.isActive) return;
      final onTop =
          (ModalRoute.of(context)?.isCurrent ?? true) &&
          !Navigator.of(context, rootNavigator: true).canPop();
      if (!onTop) return;
      final user = FirebaseFirestore.instance.collection('users').doc(uid);
      int dismissed;
      try {
        dismissed =
            (((await user.get()).data()?['preferences']
                        as Map?)?['checkInPopupDismissals']
                    as num?)
                ?.toInt() ??
            0;
      } catch (_) {
        return;
      }
      if (!mounted || !checkInPopupDue(checkIn, DateTime.now(), dismissed)) {
        return;
      }
      // Once a day, wherever it's answered.
      unawaited(_saveCheckIn({'prompted': true}));
      final answered = await _openCheckIn(checkIn!) == true;
      try {
        await user.set({
          'preferences': {
            'checkInPopupDismissals': answered ? 0 : FieldValue.increment(1),
          },
        }, SetOptions(merge: true));
      } catch (_) {
        // The count is only a courtesy; the pop-up still shows once a day.
      }
    });
  }

  /// Today's wake time as last seen, so new sleep can refresh Your Day.
  Object? _seenWakeTime;
  Timer? _sleepRefreshTimer;

  /// The forecast's sleep times arrive with the metrics stream, but its sleep
  /// need comes from Capacity, which the server recalculates once the sleep
  /// lands. Refetch it shortly after today's sleep changes.
  void _refreshForNewSleep(Object? wakeTime) {
    final key = (_streamsDayKey, wakeTime);
    if (_seenWakeTime == null) {
      _seenWakeTime = key;
      return;
    }
    if (_seenWakeTime == key) return;
    _seenWakeTime = key;
    _sleepRefreshTimer?.cancel();
    _sleepRefreshTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() {
        _effortContextFuture = null;
        _effortContextDate = null;
      });
    });
  }

  void _syncMoodAfterBuild(String savedMood, double savedMoodScore) {
    if ((savedMood == _currentMood &&
            savedMoodScore.round() == _currentMoodScore.round()) ||
        (savedMood == _pendingMoodSync &&
            savedMoodScore.round() == _pendingMoodScoreSync?.round())) {
      return;
    }
    _pendingMoodSync = savedMood;
    _pendingMoodScoreSync = savedMoodScore;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final mood = _pendingMoodSync;
      final score = _pendingMoodScoreSync;
      _pendingMoodSync = null;
      _pendingMoodScoreSync = null;
      if (mood == null || score == null) return;
      if (mood == _currentMood && score.round() == _currentMoodScore.round()) {
        return;
      }
      setState(() {
        _currentMood = mood;
        _currentMoodScore = score;
      });
    });
  }

  void _queueHomeWidgetPublish(_HomeWidgetSnapshot snapshot) {
    _latestHomeWidgetSnapshot = snapshot;
    if (!widget.isActive ||
        snapshot.signature == _lastPublishedHomeWidgetSignature ||
        snapshot.signature == _homeWidgetPublishInProgressSignature ||
        snapshot.signature == _queuedHomeWidgetSnapshot?.signature) {
      return;
    }
    _queuedHomeWidgetSnapshot = snapshot;
    if (_homeWidgetPublishScheduled || _homeWidgetPublishInProgress) return;
    _homeWidgetPublishScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeWidgetPublishScheduled = false;
      if (!mounted) return;
      unawaited(_drainHomeWidgetPublishQueue());
    });
  }

  Future<void> _drainHomeWidgetPublishQueue() async {
    if (_homeWidgetPublishInProgress || !mounted || !widget.isActive) return;
    _homeWidgetPublishInProgress = true;
    try {
      while (mounted && widget.isActive) {
        final snapshot = _queuedHomeWidgetSnapshot;
        if (snapshot == null) break;
        _queuedHomeWidgetSnapshot = null;
        _homeWidgetPublishInProgressSignature = snapshot.signature;
        await HomeWidgetService.publish(
          stressScore: snapshot.stressScore,
          steps: snapshot.steps,
          activeCalories: snapshot.activeCalories,
          exerciseMinutes: snapshot.exerciseMinutes,
          goals: snapshot.goals,
          latestHeartRate: snapshot.latestHeartRate?.bpm,
          latestHeartRateAt: snapshot.latestHeartRate?.timestamp,
          averageHeartRate: snapshot.averageHeartRate,
          minimumHeartRate: snapshot.minimumHeartRate,
          maximumHeartRate: snapshot.maximumHeartRate,
          sleepHours: snapshot.sleepHours,
          sleepUpdatedAt: snapshot.sleepUpdatedAt,
          sleepStages: snapshot.sleepStages,
          stressUpdatedAt: snapshot.stressUpdatedAt,
          stressDrivers: snapshot.stressDrivers,
        );
        if (!mounted) return;
        _lastPublishedHomeWidgetSignature = snapshot.signature;
      }
    } finally {
      _homeWidgetPublishInProgressSignature = null;
      _homeWidgetPublishInProgress = false;
    }
  }

  /// The first name from sign-in or onboarding; null when none was given
  /// (email sign-up without a name, Apple's hidden name).
  String? _firstName() {
    final name = FirebaseAuth.instance.currentUser?.displayName?.trim() ?? '';
    return name.isEmpty ? null : name.split(RegExp(r'\s+')).first;
  }

  String _todayPeriod() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  DateTime? _stressUpdatedAt(Map? stress) {
    final raw = stress?['computedAt'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  DateTime? _metricUpdatedAt(Map? metric) {
    final raw = metric?['syncedAt'] ?? metric?['updatedAt'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  double? _metricNumber(
    Map<String, dynamic>? day,
    String metric,
    String field,
  ) {
    final value = (day?[metric] as Map?)?[field];
    return value is num ? value.toDouble() : null;
  }

  List<String> _sleepStageNames(Map? sleep) {
    final stages = sleep?['stages'];
    if (stages is! Map) return const [];
    return stages.entries
        .where((entry) => entry.value is num && (entry.value as num) > 0)
        .map((entry) => entry.key.toString())
        .toList(growable: false);
  }

  void _showStressScoreExplanation() {
    showInfoSheet(
      context,
      icon: CupertinoIcons.waveform_path_ecg,
      title: 'Your stress score',
      summary:
          'Vivordo combines signals such as heart rate, HRV, sleep, activity, '
          'and mood with your personal baseline. Lower scores generally mean '
          'your body is showing fewer signs of stress.',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (FirebaseAuth.instance.currentUser == null) {
      return _buildScaffold(
        stressScore: null,
        stressUpdatedAt: null,
        stressUsual: 50,
        stressDrivers: const [],
        stressLoading: false,
        sleepHours: null,
        sleepIsWhoop: false,
        steps: 0,
        activeCalories: 0,
        exerciseMinutes: 0,
        noActivitySource: false,
        healthExerciseMinutes: null,
        metricsLoading: false,
        latestHeartRate: null,
        hrLoading: false,
        moodScore: null,
      );
    }

    return VisibleStreamBuilder<MetricWindow>(
      key: ValueKey((_streamsUid, _streamsDayKey)),
      stream: _todayStream,
      builder: (context, todaySnap) {
        final bool loading =
            !todaySnap.hasData &&
            todaySnap.connectionState == ConnectionState.waiting;
        final data = todaySnap.data?.days[_streamsDayKey];

        final stressMap = data?['stress'] as Map?;
        final hrvMap = data?['hrv'] as Map?;
        final sleepMap = data?['sleep'] as Map?;
        final sleepIsWhoop = sleepMap?['source'] == 'whoop';
        if (!loading) _refreshForNewSleep(sleepMap?['wakeTime']);
        final stepsMap = data?['steps'] as Map?;
        _todayStepsByHour = stepsMap?['byHour'] as List?;
        final activeCaloriesMap = data?['active_calories'] as Map?;
        final exerciseTimeMap = data?['exercise_time'] as Map?;
        final moodMap = data?['mood'] as Map?;
        final checkIn = data?['morning_check_in'] as Map?;

        // Stress: prefer the LIVE accumulating BaaS value, then the day's
        // mean, then the HRV-derived fallback.
        //
        // `current` is where the score stands right now — it opens each day at
        // the user's personal anchor and builds through the day. `avg` is that
        // day's mean across every reading, which is the right number for the
        // history chart but lags the live one here: at 9 PM after a hard day
        // the mean still carries the calm morning. Documents written before
        // the intraday layer have no `current` and fall through to `avg`,
        // rendering exactly as they did before.
        final double? stressScore =
            (stressMap?['current'] as num?)?.toDouble() ??
            (stressMap?['avg'] as num?)?.toDouble() ??
            (hrvMap?['stressScore'] as num?)?.toDouble();

        final sleepHours = (sleepMap?['avg'] as num?)?.toDouble();
        if (!loading) _maybeShowCheckInPopup(checkIn, sleepHours);
        final CheckInSleep checkInSleep = (
          hours: sleepHours,
          manual: sleepMap?['source'] == 'manual',
          bedtime: (sleepMap?['bedtime'] as Timestamp?)?.toDate(),
          wake: (sleepMap?['wakeTime'] as Timestamp?)?.toDate(),
        );
        if (_sleepLive.value != checkInSleep) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => mounted ? _sleepLive.value = checkInSleep : null,
          );
        }

        final steps = (stepsMap?['sum'] as num?)?.toInt();
        final activeCalories =
            (activeCaloriesMap?['sum'] as num?)?.round() ?? 0;
        final exerciseMinutes = (exerciseTimeMap?['sum'] as num?)?.round() ?? 0;

        final savedMoodLabel = moodMap?['label'] as String?;
        final savedMoodScore =
            (moodMap?['avg'] as num?)?.toDouble() ??
            (savedMoodLabel == null
                ? null
                : MetricsService.moodScoreForLabel(savedMoodLabel));
        final savedMood =
            savedMoodLabel ??
            (savedMoodScore == null
                ? null
                : MetricsService.moodLabelForScore(savedMoodScore));
        if (savedMood != null && savedMoodScore != null && !_isSavingMood) {
          _syncMoodAfterBuild(savedMood, savedMoodScore);
        }

        return VisibleStreamBuilder<MetricWindow>(
          stream: _latestScanStream,
          builder: (context, scanSnap) {
            if (scanSnap.hasError || scanSnap.data?.error != null) {
              // Keep a transport failure distinguishable from missing readings;
              // the repository retains the last successfully received window.
              debugPrint(
                'HomeScreen: metrics history listener failed, heart rate '
                'may be cached: ${scanSnap.error ?? scanSnap.data?.error}',
              );
            }
            final metricsSummary = _metricsSummaryFor(scanSnap.data);
            final latestHeartRate = metricsSummary.latestHeartRate;
            final displayedStressScore =
                stressScore ?? metricsSummary.stressAnchor;
            // The usual Stress detail compares with: today's anchor.
            final stressUsual =
                (stressMap?['anchor'] as num?)?.toDouble() ??
                metricsSummary.stressAnchor ??
                50;
            final stressDrivers = homeStressDrivers(stressMap?['top_drivers']);
            // Nothing supplying activity this past week: show a way to
            // connect instead of zeros that look like a still day.
            final noActivitySource =
                scanSnap.hasData &&
                !hasActivityData([data, ...scanSnap.data!.days.values]);
            final stressStillLoading =
                loading ||
                (stressScore == null &&
                    scanSnap.connectionState == ConnectionState.waiting &&
                    !scanSnap.hasData);

            if (data != null) {
              _queueHomeWidgetPublish(
                _HomeWidgetSnapshot(
                  stressScore: displayedStressScore,
                  steps: steps ?? 0,
                  activeCalories: activeCalories,
                  exerciseMinutes: exerciseMinutes,
                  goals: _activityGoals,
                  latestHeartRate: latestHeartRate,
                  averageHeartRate: _metricNumber(data, 'heart_rate', 'avg'),
                  minimumHeartRate: _metricNumber(data, 'heart_rate', 'min'),
                  maximumHeartRate: _metricNumber(data, 'heart_rate', 'max'),
                  sleepHours: (sleepMap?['avg'] as num?)?.toDouble(),
                  sleepUpdatedAt: _metricUpdatedAt(sleepMap),
                  sleepStages: _sleepStageNames(sleepMap),
                  stressUpdatedAt: _stressUpdatedAt(stressMap),
                  stressDrivers: stressDrivers
                      .map((driver) => driver.label)
                      .toList(growable: false),
                ),
              );
            }

            // isComputing reflects a computeAndSave() network round trip
            // actually in flight — separate from stressStillLoading
            // (which is about the Firestore listener) — so the UI can
            // show a small "Updating…" hint over displayedStressScore
            // (today's, or the anchor fallback) while a fresh one is
            // being fetched, same as any other syncing tracked metric.
            return ValueListenableBuilder<bool>(
              valueListenable: StressScoreService.isComputing,
              builder: (context, computingStress, _) => _buildScaffold(
                stressScore: displayedStressScore,
                stressUpdatedAt: _stressUpdatedAt(stressMap),
                stressUsual: stressUsual,
                stressDrivers: stressDrivers,
                stressUpdating: computingStress,
                stressLoading: stressStillLoading,
                sleepHours: sleepHours,
                sleepIsWhoop: sleepIsWhoop,
                steps: steps ?? 0,
                activeCalories: activeCalories,
                exerciseMinutes: exerciseMinutes,
                noActivitySource: noActivitySource,
                healthExerciseMinutes: (exerciseTimeMap?['healthSum'] as num?)
                    ?.toDouble(),
                metricsLoading: loading,
                latestHeartRate: latestHeartRate,
                hrLoading:
                    scanSnap.connectionState == ConnectionState.waiting &&
                    !scanSnap.hasData,
                moodScore: savedMoodScore,
                sleepNights: metricsSummary.sleepNights,
                checkIn: loading ? null : checkIn ?? const {},
              ),
            );
          },
        );
      },
    );
  }

  Future<List<gcal.Event>> _loadReachableWindowEvents(
    DateTime todayStart,
  ) async {
    try {
      final events = await CalendarService.getWeekEvents(
        todayStart,
      ).timeout(const Duration(seconds: 15), onTimeout: () => <gcal.Event>[]);
      // Keeps the next week of morning check-in reminders scheduled.
      unawaited(CheckInReminders.sync());
      unawaited(WeeklyReviewService.syncReminder());
      unawaited(
        WindDownReminders.sync(
          tomorrowFirstEvent: _firstTimedStart(
            events,
            todayStart.add(const Duration(days: 1)),
          ),
        ),
      );
      final signedIn = await CalendarService.isAnyConnected();
      if (!signedIn) {
        await NotificationService().cancelCalendarCheckIn();
        return [];
      }

      await _scheduleFinalEventCheckIn(events, todayStart);
      return events;
    } catch (e) {
      debugPrint('Reachable windows calendar load failed: $e');
      return [];
    }
  }

  /// The first timed, uncancelled event starting on [day].
  DateTime? _firstTimedStart(List<gcal.Event> events, DateTime day) {
    final next = day.add(const Duration(days: 1));
    return (events
            .where((event) => event.status != 'cancelled')
            .map((event) => event.start?.dateTime?.toLocal())
            .whereType<DateTime>()
            .where((start) => !start.isBefore(day) && start.isBefore(next))
            .toList()
          ..sort())
        .firstOrNull;
  }

  Future<void> _scheduleFinalEventCheckIn(
    List<gcal.Event> events,
    DateTime todayStart,
  ) async {
    final tomorrow = todayStart.add(const Duration(days: 1));
    final eventEnds =
        events
            .where((event) => event.status != 'cancelled')
            .map((event) => event.end?.dateTime?.toLocal())
            .whereType<DateTime>()
            .where((end) => !end.isBefore(todayStart) && end.isBefore(tomorrow))
            .toList()
          ..sort();

    if (eventEnds.isEmpty) {
      await NotificationService().cancelCalendarCheckIn();
      return;
    }

    await NotificationService().scheduleCalendarCheckIn(eventEnds.last);
  }

  Future<List<gcal.Event>> _getReachableWindowEventsFuture(
    DateTime todayStart,
  ) {
    final normalizedDate = DateTime(
      todayStart.year,
      todayStart.month,
      todayStart.day,
    );

    if (_reachableWindowEventsFuture != null &&
        _reachableWindowEventsDate != null &&
        _reachableWindowEventsDate!.year == normalizedDate.year &&
        _reachableWindowEventsDate!.month == normalizedDate.month &&
        _reachableWindowEventsDate!.day == normalizedDate.day) {
      return _reachableWindowEventsFuture!;
    }

    _reachableWindowEventsDate = normalizedDate;
    _reachableWindowEventsFuture = _loadReachableWindowEvents(normalizedDate);
    return _reachableWindowEventsFuture!;
  }

  Future<List<_ScoredReachableEvent>> _getReachableWindowScoresFuture(
    DateTime todayStart,
  ) {
    final normalizedDate = DateUtils.dateOnly(todayStart);
    if (_reachableWindowScoresFuture != null &&
        DateUtils.isSameDay(_reachableWindowScoresDate, normalizedDate)) {
      return _reachableWindowScoresFuture!;
    }

    _reachableWindowScoresDate = normalizedDate;
    _reachableWindowScoresFuture = _loadReachableWindowScores(normalizedDate);
    return _reachableWindowScoresFuture!;
  }

  Future<List<_ScoredReachableEvent>> _loadReachableWindowScores(
    DateTime todayStart,
  ) async {
    final events = await _getReachableWindowEventsFuture(todayStart);
    await CalendarCognitiveLoadService.loadChosenTypes();
    final timedEvents = events.where((event) {
      return event.status != 'cancelled' &&
          (event.transparency != 'transparent' ||
              CalendarCognitiveLoadService.hasChosenType(event.summary)) &&
          !(event.attendees?.any(
                (a) => a.self == true && a.responseStatus == 'declined',
              ) ??
              false) &&
          event.start?.dateTime != null &&
          event.end?.dateTime != null;
    }).toList();

    final inputs = <CalendarCognitiveEvent>[];
    for (var i = 0; i < timedEvents.length; i++) {
      final event = timedEvents[i];
      final start = event.start!.dateTime!.toLocal();
      final end = event.end!.dateTime!.toLocal();
      final selfAttendee = event.attendees
          ?.where((attendee) => attendee.self == true)
          .firstOrNull;
      inputs.add(
        CalendarCognitiveEvent(
          id: _reachableEventKey(event, i),
          title: event.summary ?? 'Calendar event',
          description: event.description ?? '',
          start: start,
          end: end,
          attendeeCount: event.attendees?.length ?? 0,
          isOrganizer: event.organizer?.self == true,
          isOptional: selfAttendee?.optional == true,
          isOnlineMeeting:
              event.hangoutLink?.isNotEmpty == true ||
              event.conferenceData != null,
          showsAsFree: event.transparency == 'transparent',
        ),
      );
    }

    // Claude sorts what the local rules can't, with the user's AI consent,
    // so the chart matches the server's Effort.
    final scores = await CalendarCognitiveLoadService.scoreEvents(
      inputs,
      allowAi: true,
    );
    return List.generate(
      timedEvents.length,
      (index) => _ScoredReachableEvent(
        event: timedEvents[index],
        score: scores[index],
        input: inputs[index],
      ),
    );
  }

  String _reachableEventKey(gcal.Event event, int index) =>
      '${CalendarService.isOutlook(event) ? 'outlook' : 'google:${CalendarService.calendarIdForEvent(event) ?? ''}'}:'
      '${event.id ?? event.iCalUID ?? index}:${event.start?.dateTime?.toUtc().toIso8601String()}';

  Widget _buildScaffold({
    required double? stressScore,
    required DateTime? stressUpdatedAt,
    required double stressUsual,
    required List<HomeStressDriver> stressDrivers,
    bool stressUpdating = false,
    required bool stressLoading,
    required double? sleepHours,
    required bool sleepIsWhoop,
    required int steps,
    required int activeCalories,
    required int exerciseMinutes,
    required bool noActivitySource,
    required double? healthExerciseMinutes,
    required bool metricsLoading,
    required LatestHeartRateReading? latestHeartRate,
    required bool hrLoading,
    required double? moodScore,
    List<SleepPeriod> sleepNights = const [],
    Map? checkIn,
  }) {
    return Scaffold(
      backgroundColor: context.vivordoColors.page,
      body: CollapsingTitle(
        title: 'Home',
        threshold: 60,
        child: SafeArea(
          // With the iPhone Duo's side rail nothing covers the bottom edge, so the
          // page runs under it like a native list instead of stopping short of it.
          bottom: !DuoPose.of(context).trailingTabBar,
          child: _buildPage(
            _buildSections(
              sleepNights: sleepNights,
              healthExerciseMinutes: healthExerciseMinutes,
              activeCalories: activeCalories,
              sleepHours: sleepHours,
              latestHeartRate: latestHeartRate,
              top: [
                _buildHeader(),
                const SizedBox(height: 20),
                const FinishSetupCard(),
                GestureDetector(
                  key: widget.rightNowKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _push(const StressDetailScreen()),
                  child: Selector<ThemeController, bool>(
                    selector: (_, c) => c.showScoreNumbers,
                    builder: (context, showNumbers, _) => HomeStressCard(
                      score: stressScore,
                      updatedAt: stressUpdatedAt,
                      usual: stressUsual,
                      drivers: stressDrivers,
                      steps: steps,
                      loading: stressLoading,
                      updating: stressUpdating,
                      revealScore: widget.revealStress,
                      onInfoTap: _showStressScoreExplanation,
                      showWhoopBadge:
                          sleepIsWhoop ||
                          latestHeartRate?.source == 'whoop_ble',
                      showNumbers: showNumbers,
                      onScanTap: widget.onScanTap,
                    ),
                  ),
                ),
                _buildCheckIn(checkIn),
                const SizedBox(height: 12),
                KeyedSubtree(
                  key: widget.vitalsKey,
                  child: _buildVitals(
                    sleepHours: sleepHours,
                    heartRate: latestHeartRate?.bpm,
                    moodScore: moodScore,
                    loading: metricsLoading,
                    hrLoading: hrLoading,
                  ),
                ),
                const SizedBox(height: 12),
                noActivitySource
                    ? _connectActivityCard()
                    : _buildActivityCard(
                        steps: steps,
                        activeCalories: activeCalories,
                        exerciseMinutes: exerciseMinutes,
                      ),
                const SizedBox(height: 12),
                KeyedSubtree(key: widget.circleKey, child: _buildCircleCard()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _refreshHome() async {
    _refreshHomeCalendarCards();
    await _hourlyHeartKey.currentState?.refresh(force: true);
  }

  /// One scrolling pane of the page; [refresh] adds pull-to-refresh.
  Widget _scroll(Widget child, {double side = 0, bool refresh = false}) {
    final scroll = SingleChildScrollView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      padding: EdgeInsets.fromLTRB(side, 16, side, 160),
      child: child,
    );
    return refresh
        ? RefreshIndicator(
            onRefresh: hapticRefresh(_refreshHome),
            child: scroll,
          )
        : scroll;
  }

  /// One scrolling column on a phone. On an unfolded iPhone Duo
  /// [_buildSections] has already made two panes that scroll on their own.
  Widget _buildPage(Widget sections) => DuoPose.of(context).twoPane
      ? Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: sections,
        )
      : _scroll(sections, side: 20, refresh: true);

  /// The Home sections: [top] (greeting, stress, vitals, activity, Circle)
  /// and then Your day and Insights. One column on a phone. On an unfolded
  /// iPhone Duo what the closed phone showed stays on the right, with
  /// Insights under Circle, and Your day takes the pane across the hinge.
  Widget _buildSections({
    required List<Widget> top,
    required List<SleepPeriod> sleepNights,
    required double? healthExerciseMinutes,
    required int activeCalories,
    required double? sleepHours,
    required LatestHeartRateReading? latestHeartRate,
  }) {
    final day = [
      KeyedSubtree(
        key: widget.yourDayKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSectionTitle(
              "Your day",
              trailing: [
                _infoButton(
                  label: 'How Your Day works',
                  onTap: _showReachableWindowsInfo,
                ),
                TextButton(
                  onPressed: widget.onMyDayTap,
                  style: TextButton.styleFrom(
                    foregroundColor: accentPurple,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: const Text('Open My Day ›'),
                ),
              ],
            ),
            _buildDayLoad(
              sleepNights,
              healthMinutes: healthExerciseMinutes,
              calories: activeCalories.toDouble(),
            ),
            _publishPatternEvents(),
          ],
        ),
      ),
      KeyedSubtree(
        key: widget.insightsKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSectionTitle('Insights'),
            _buildInsights(
              sleepHours: sleepHours,
              hasHeartRate: latestHeartRate != null,
            ),
          ],
        ),
      ),
    ];
    if (!DuoPose.of(context).twoPane) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [...top, ...day],
      );
    }
    return DuoPanes(
      leftInset: 20,
      cover: _scroll(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [...top, day[1]],
        ),
        refresh: true,
      ),
      extra: _scroll(day[0]),
    );
  }

  /// The daily check-in (docs/scores.md §4) as a one-line row, from 5 AM
  /// until both questions are answered or it's put off with "Not today".
  /// It opens the same sheet as the morning pop-up. [checkIn] is null until
  /// today's metrics load.
  Widget _buildCheckIn(Map? checkIn) {
    if (!checkInDue(checkIn, DateTime.now())) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: CheckInRow(
        left: [
          checkIn!['feel'],
          checkIn['sleep'],
        ].where((a) => a is! num).length,
        onTap: () async {
          if (await _openCheckIn(checkIn) == false) {
            unawaited(_saveCheckIn({'dismissed': true}));
          }
        },
      ),
    );
  }

  /// A night typed into the check-in, saved as the wake day's sleep in the
  /// shape Apple Health sync writes, as time in bed. Recorded sleep that
  /// syncs later replaces it; an empty read never clears it
  /// (emptyReadMayClearSavedMetric).
  Future<void> _saveManualSleep(DateTime bedtime, DateTime wake) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final day = localDayKey(wake);
    final minutes = wake.difference(bedtime).inMilliseconds / 60000;
    final hours = minutes / 60;
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('metrics_daily')
          .doc(day)
          .set({
            'sleep': {
              'avg': hours,
              'min': hours,
              'max': hours,
              'unit': 'hours',
              'dimension': 'sleep',
              'entries': [
                {
                  'start': Timestamp.fromDate(bedtime),
                  'end': Timestamp.fromDate(wake),
                  'minutes': minutes,
                },
              ],
              'bedtime': Timestamp.fromDate(bedtime),
              'wakeTime': Timestamp.fromDate(wake),
              'measure': 'inBed',
              'source': 'manual',
              'syncedAt': FieldValue.serverTimestamp(),
            },
            'date': day,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
    } catch (error) {
      debugPrint('Save manual sleep failed: $error');
      if (mounted) {
        showToast(
          context,
          "Couldn't save your sleep times. Try again.",
          kind: ToastKind.error,
        );
      }
    }
  }

  /// Saves answers to today's `metrics_daily.morning_check_in`, which the
  /// server's Capacity reads. [mood] is also saved as the mood check-in.
  Future<void> _saveCheckIn(Map<String, Object> fields, {String? mood}) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      await Future.wait([
        FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .collection('metrics_daily')
            .doc(localDayKey(DateTime.now()))
            .set({'morning_check_in': fields}, SetOptions(merge: true)),
        if (mood != null) MetricsService.saveMoodCheckIn(mood),
      ]);
      // Answered or dismissed: today's 10 AM reminder isn't needed.
      unawaited(CheckInReminders.sync());
    } catch (error) {
      debugPrint('Save morning check-in failed: $error');
      if (mounted) {
        showToast(
          context,
          "Couldn't save your check-in. Try again.",
          kind: ToastKind.error,
        );
      }
    }
  }

  void _push(Widget screen) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => screen));

  /// The card every Home section sits on, in My Day's style.
  Widget _card({required Widget child, VoidCallback? onTap}) => Material(
    color: context.vivordoColors.card,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: BorderSide(color: Colors.black.withValues(alpha: .07)),
    ),
    clipBehavior: Clip.antiAlias,
    child: onTap == null ? child : InkWell(onTap: onTap, child: child),
  );

  Widget _divider() => VerticalDivider(
    width: 1,
    thickness: 1,
    color: context.vivordoColors.border,
  );

  Widget _buildHeader() {
    final colors = context.vivordoColors;
    final now = DateTime.now();
    final name = _firstName();
    final date = DateFormat('EEE, MMM d').format(now);
    final greeting = timeOfDayGreeting(now);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name == null ? '$date · $greeting' : '$date · $greeting, $name',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              // The tab's name, like the other tabs, so the small title
              // that replaces it on scroll (CollapsingTitle) matches.
              Text(
                'Home',
                maxLines: 1,
                textScaler: MediaQuery.textScalerOf(
                  context,
                ).clamp(maxScaleFactor: 1.5),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            VisibleStreamBuilder<CircleProfile?>(
              stream: _circleProfileStream,
              builder: (context, snapshot) {
                final profile = snapshot.data;
                return _HomeCircleProfileButton(
                  profile: profile,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => profile == null
                          ? const CircleScreen()
                          : CircleUserProfilePage(
                              profile: profile,
                              isOwner: true,
                            ),
                    ),
                  ),
                );
              },
            ),
            const SizedBox(width: 10),
            Tooltip(
              message: 'App Settings',
              child: GestureDetector(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ),
                child: Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: context.vivordoColors.card,
                    shape: BoxShape.circle,
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x14000000),
                        blurRadius: 12,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: const Icon(
                    CupertinoIcons.gear,
                    color: accentPurple,
                    size: 22,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The most the three-column tiles grow with the system text size.
  static const _tileTextScale = 1.25;

  Widget _buildVitals({
    required double? sleepHours,
    required int? heartRate,
    required double? moodScore,
    required bool loading,
    required bool hrLoading,
  }) => _card(
    // Three columns: past this size the labels would only truncate.
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: _tileTextScale,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _vital(
                icon: CupertinoIcons.moon_fill,
                color: accentPurple,
                value: sleepHours == null ? null : hoursMinutes(sleepHours),
                label: 'Sleep',
                loading: loading,
                onTap: () => _push(const SleepDetailScreen()),
              ),
            ),
            _divider(),
            Expanded(
              child: _vital(
                icon: CupertinoIcons.heart_fill,
                color: _heartRed,
                value: heartRate?.toString(),
                label: heartRate == null ? 'Heart rate' : 'bpm',
                loading: hrLoading,
                onTap: () => _push(const HeartRateDetailScreen()),
              ),
            ),
            _divider(),
            Expanded(
              child: Selector<ThemeController, bool>(
                selector: (_, c) => c.showScoreNumbers,
                builder: (context, showNumbers, _) => _vital(
                  icon: CupertinoIcons.smiley,
                  color: _moodOrange,
                  // Words mode shows the check-in's word, not its score.
                  value: moodScore == null
                      ? null
                      : showNumbers
                      ? moodScore.round().toString()
                      : MetricsService.moodLabelForScore(moodScore),
                  label: 'Mood',
                  loading: loading,
                  emptyAction: 'Check in',
                  onTap: _showMoodCheck,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _vital({
    required IconData icon,
    required Color color,
    required String? value,
    required String label,
    required bool loading,
    required VoidCallback onTap,
    String? emptyAction,
  }) {
    final colors = context.vivordoColors;
    final shown = value ?? emptyAction ?? 'No data';
    return Semantics(
      button: true,
      label: loading ? '$label, loading' : '$label, $shown',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .13),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color, size: 17),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (loading)
                      _LoadingBlock(color: colors.cardMuted)
                    else
                      // Shrinks to fit the narrow column at large text.
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: NumericText(
                          shown,
                          style: TextStyle(
                            fontSize: value == null ? 13 : 15.5,
                            fontWeight: FontWeight.w800,
                            color: value != null
                                ? colors.textPrimary
                                : emptyAction != null
                                ? accentPurple
                                : colors.textSecondary,
                          ),
                        ),
                      ),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// A small text button for an empty state's one-tap fix.
  Widget _insightAction(String label, VoidCallback onTap) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      foregroundColor: accentPurple,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 34),
      backgroundColor: accentPurple.withValues(alpha: .08),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    child: Text(
      label,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
    ),
  );

  /// In place of the activity card when nothing supplies activity.
  Widget _connectActivityCard() {
    final colors = context.vivordoColors;
    return _card(
      onTap: () => _push(const SettingsScreen()),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
        child: Row(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: colors.cardMuted, width: 6),
              ),
              child: Icon(
                Icons.directions_walk_rounded,
                color: colors.textSecondary,
                size: 22,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Connect Apple Health',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'To see your steps, calories and exercise',
                    style: TextStyle(color: colors.textSecondary, fontSize: 13),
                  ),
                ],
              ),
            ),
            Icon(CupertinoIcons.chevron_right, color: colors.textSecondary),
          ],
        ),
      ),
    );
  }

  Widget _buildActivityCard({
    required int steps,
    required int activeCalories,
    required int exerciseMinutes,
  }) {
    final colors = context.vivordoColors;
    final goals = _activityGoals;
    double progress(int value, int goal) =>
        goal <= 0 ? 0 : (value / goal).clamp(0.0, 1.0);
    Widget ring(double size, double value, Color color, double stroke) =>
        SizedBox(
          width: size,
          height: size,
          child: CircularProgressIndicator(
            value: value,
            strokeWidth: stroke,
            color: color,
            backgroundColor: colors.cardMuted,
          ),
        );
    return _card(
      onTap: widget.onFitnessTap,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: _tileTextScale,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
          child: Row(
            children: [
              Semantics(
                label:
                    'Activity: steps $steps of ${goals.steps}, '
                    '$activeCalories of ${goals.activeCalories} calories, '
                    '$exerciseMinutes of ${goals.exerciseMinutes} exercise minutes',
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      ring(52, progress(steps, goals.steps), accentPurple, 6),
                      ring(
                        36,
                        progress(activeCalories, goals.activeCalories),
                        _calorieOrange,
                        6,
                      ),
                      ring(
                        20,
                        progress(exerciseMinutes, goals.exerciseMinutes),
                        _exerciseGreen,
                        5,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _activityNumber(
                          NumberFormat.decimalPattern().format(steps),
                          'steps',
                          first: true,
                          onTap: () => _push(const StepsDetailScreen()),
                        ),
                      ),
                      _divider(),
                      Expanded(
                        child: _activityNumber('$activeCalories', 'cal'),
                      ),
                      _divider(),
                      Expanded(
                        child: _activityNumber(
                          '${exerciseMinutes}m',
                          'exercise',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const _HomeWorkoutStreakBadge(),
              Icon(CupertinoIcons.chevron_right, color: colors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  Widget _activityNumber(
    String value,
    String label, {
    bool first = false,
    VoidCallback? onTap,
  }) {
    final colors = context.vivordoColors;
    final number = Padding(
      padding: EdgeInsets.only(left: first ? 0 : 10, top: 2, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: NumericText(
              value,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: colors.textPrimary,
              ),
            ),
          ),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: colors.textSecondary),
          ),
        ],
      ),
    );
    if (onTap == null) return number;
    return Semantics(
      button: true,
      label: '$value $label. Opens step details.',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: number,
      ),
    );
  }

  Widget _buildSectionTitle(String title, {List<Widget> trailing = const []}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 24, 0, 8),
        // At least 36pt, taller when large text wraps the title.
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: context.vivordoColors.textSecondary,
                  ),
                ),
              ),
              ...trailing,
            ],
          ),
        ),
      );

  Widget _infoButton({required String label, required VoidCallback onTap}) =>
      IconButton(
        tooltip: label,
        onPressed: onTap,
        visualDensity: VisualDensity.compact,
        icon: Icon(
          CupertinoIcons.info,
          size: 19,
          color: context.vivordoColors.textSecondary,
        ),
      );

  Future<void> _showReachableWindowsInfo() => showInfoSheet(
    context,
    icon: CupertinoIcons.chart_bar_alt_fill,
    title: 'How Your Day works',
    summary:
        'Each bar is one hour, 7 AM to midnight. Taller, warmer bars are busier '
        'hours. Effort and ratings are estimates.',
    items: const [
      AppleInfoItem(
        'Solid and outlined bars',
        'Solid is what the day has taken so far (Effort); outlined is what\'s '
            'still planned (Demand). Workouts are teal.',
        icon: CupertinoIcons.chart_bar,
      ),
      AppleInfoItem(
        'What counts',
        'Calendar events are rated by how demanding they look; ones that '
            'can\'t be rated count as moderate. Priorities count once ticked '
            'off. Long items, overlaps, back-to-back runs and anything after '
            'your end-of-day time make an hour busier.',
        icon: CupertinoIcons.calendar,
      ),
      AppleInfoItem(
        'So far',
        'Compares today with your usual by this time of day, once there are '
            '14 days to compare with.',
        icon: CupertinoIcons.clock,
      ),
      AppleInfoItem(
        'Energy line',
        'Your energy forecast from your sleep and body clock, with last '
            'night above it. Tap either to see what shaped today.',
        icon: CupertinoIcons.waveform_path,
      ),
      AppleInfoItem(
        'Next free stretch',
        'Your next 30+ minutes free. Tap Plan it to fill it, or tap a bar '
            'to see its busiest event.',
        icon: CupertinoIcons.sparkles,
      ),
    ],
  );

  Widget _buildCircleCard() {
    final colors = context.vivordoColors;
    return _card(
      onTap: () => _push(const CircleScreen()),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
        child: ListenableBuilder(
          listenable: Listenable.merge([_friendsSnapshot, _engagementSnapshot]),
          builder: (context, _) {
            final friends =
                _friendsSnapshot.value.data ?? const <CircleProfile>[];
            final engagement =
                _engagementSnapshot.value.data ??
                const CircleDailyEngagement(likes: 0, comments: 0);
            final comments = engagement.comments;
            return Row(
              children: [
                if (friends.isEmpty)
                  VisibleStreamBuilder<CircleProfile?>(
                    stream: _circleProfileStream,
                    builder: (context, snapshot) {
                      final profile = snapshot.data;
                      final name = profile?.username.trim() ?? '';
                      return _AvatarStack([
                        (
                          initial: name.isEmpty ? 'Y' : name[0].toUpperCase(),
                          photoUrl: profile?.photoUrl,
                        ),
                        // No friends yet: invite someone.
                        (initial: null, photoUrl: null),
                      ]);
                    },
                  )
                else
                  _AvatarStack([
                    for (final friend in friends.take(3))
                      (
                        initial: friend.username.trim().isEmpty
                            ? '?'
                            : friend.username.trim()[0].toUpperCase(),
                        photoUrl: friend.photoUrl,
                      ),
                  ]),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Circle',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${friends.length} '
                        '${friends.length == 1 ? 'friend' : 'friends'} · '
                        '$comments ${comments == 1 ? 'update' : 'updates'}',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (engagement.likes > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: accentPurple.withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          CupertinoIcons.heart,
                          color: accentPurple,
                          size: 15,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '${engagement.likes} new',
                          style: const TextStyle(
                            color: accentPurple,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                Icon(CupertinoIcons.chevron_right, color: colors.textSecondary),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Publishes today's repeating events that usually raise or lower your
  /// heart rate for Siri; shows nothing (the row is on My Day, under the
  /// timeline). Both futures are cached, so rebuilds don't refetch.
  Widget _publishPatternEvents() {
    final now = DateTime.now();
    return FutureBuilder(
      future: MeetingPatternsService.load(),
      builder: (context, patterns) => FutureBuilder<List<gcal.Event>>(
        future: _getReachableWindowEventsFuture(DateUtils.dateOnly(now)),
        builder: (context, events) {
          final loaded = patterns.data?.patterns;
          if (loaded == null || events.data == null) {
            return const SizedBox.shrink();
          }
          MeetingPatternsService.rememberNames(events.data!);
          final today = todaysPatternMeetings(
            patterns: loaded,
            now: now,
            events: patternEventsFrom(events.data!),
          );
          unawaited(
            publishSiriMeetings([
              for (final m in today)
                (
                  title: m.title,
                  start: m.start,
                  high: m.pattern.high,
                  lift: m.pattern.liftLabel,
                ),
            ]),
          );
          return const SizedBox.shrink();
        },
      ),
    );
  }

  Widget _buildDayLoad(
    List<SleepPeriod> sleepNights, {
    double? healthMinutes,
    double? calories,
  }) {
    final now = DateTime.now();
    final todayStart = DateUtils.dateOnly(now);
    final loading = _card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CupertinoActivityIndicator(
                color: accentPurple,
                radius: 10,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                'Reviewing today’s calendar…',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: context.vivordoColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return FutureBuilder<List<_ScoredReachableEvent>>(
      future: _getReachableWindowScoresFuture(todayStart),
      builder: (context, scoresSnapshot) => FutureBuilder<List<_ScheduleEvent>?>(
        future: _getScheduleEventsFuture(todayStart),
        builder: (context, eventsSnapshot) {
          if (scoresSnapshot.connectionState == ConnectionState.waiting ||
              eventsSnapshot.connectionState == ConnectionState.waiting) {
            return loading;
          }
          return FutureBuilder<_EffortContext>(
            future: _getEffortContextFuture(todayStart),
            builder: (context, contextSnapshot) =>
                ValueListenableBuilder<AsyncSnapshot<List<DailyPriority>>>(
                  valueListenable: _prioritySnapshot,
                  builder: (context, prioritySnapshot, _) =>
                      FutureBuilder<List<EnergyFactor>>(
                        future: DailyTagsService.energyFactorsFor(todayStart),
                        builder: (context, factors) =>
                            ValueListenableBuilder<DateTime>(
                              valueListenable: _clock,
                              // The later of the tick and the build's time,
                              // but not past midnight: the loaded events are
                              // today's until the day rollover reloads them.
                              builder: (context, clock, _) => _dayLoadCard(
                                now:
                                    clock.isAfter(now) &&
                                        DateUtils.isSameDay(clock, now)
                                    ? clock
                                    : now,
                                sleepNights: sleepNights,
                                energyFactors: factors.data ?? const [],
                                scored: scoresSnapshot.data ?? const [],
                                events: eventsSnapshot.data,
                                priorities: prioritySnapshot.data ?? const [],
                                effortContext:
                                    contextSnapshot.data ??
                                    const _EffortContext(),
                                healthMinutes: healthMinutes,
                                calories: calories,
                              ),
                            ),
                      ),
                ),
          );
        },
      ),
    );
  }

  Widget _dayLoadCard({
    required DateTime now,
    required List<SleepPeriod> sleepNights,
    required List<EnergyFactor> energyFactors,
    required List<_ScoredReachableEvent> scored,
    required List<_ScheduleEvent>? events,
    required List<DailyPriority> priorities,
    required _EffortContext effortContext,
    double? healthMinutes,
    double? calories,
  }) {
    final colors = context.vivordoColors;
    final today = DateUtils.dateOnly(now);
    final eventKeys = {for (final event in events ?? const []) event.key};
    // Timed priorities today. A priority linked to a calendar event is
    // already counted by that event, as on My Day's timeline.
    final timed = [
      for (final priority in priorities)
        if (!priority.isAllDay &&
            priority.sourceStart != null &&
            DateUtils.isSameDay(priority.sourceStart, now) &&
            !eventKeys.contains(priority.sourceEventKey))
          priority,
    ];
    // Untimed priorities (and timed ones from other days) ticked off today.
    final untimedDone = [
      for (final priority in priorities)
        if (priority.completed &&
            !timed.contains(priority) &&
            !eventKeys.contains(priority.sourceEventKey) &&
            priority.completedAt != null &&
            DateUtils.isSameDay(priority.completedAt, now))
          (doneAt: priority.completedAt!, effort: priority.planning['effort']),
    ];
    final (:from, :until) = dayLoadRange(now, [
      for (final event in events ?? const <_ScheduleEvent>[])
        (start: event.start, end: event.end),
      for (final priority in timed)
        (start: priority.sourceStart!, end: priority.timelineEnd!),
    ]);
    // Outlook events have no rating here, so they count as unknown (30), as
    // in the server's Effort.
    final outlook = [
      for (final (i, event) in (events ?? const <_ScheduleEvent>[]).indexed)
        if (event.key == null)
          (
            event: CalendarCognitiveEvent(
              id: 'outlook:$i',
              title: event.title,
              start: event.start,
              end: event.end,
            ),
            score: CognitiveLoadScore(
              eventId: 'outlook:$i',
              score: 0,
              category: 'unknown',
              reason: 'Outlook event',
              usedAi: false,
            ),
          ),
    ];
    final items = <EffortItem>[
      for (final e in scored)
        (event: e.input, score: e.score, done: false, open: false),
      for (final e in outlook)
        (event: e.event, score: e.score, done: false, open: false),
      for (final priority in timed)
        if (priorityLoadInput(
              id: 'priority:${priority.reference.path}',
              title: priority.title,
              start: priority.sourceStart!,
              end: priority.timelineEnd!,
              effort: priority.planning['effort'],
            )
            case final input)
          (
            event: input.event,
            score: input.score,
            done: priority.completed,
            open: !priority.completed,
          ),
    ];
    final effort = buildDayEffort(
      now: now,
      from: from,
      until: until,
      wrapUp: today.add(Duration(minutes: effortContext.wrapUpMinutes)),
      items: items,
      untimedDone: untimedDone,
      workouts: effortContext.workouts,
    );
    // The energy forecast (docs/scores.md §8), once any night is recorded
    // or your usual sleep times are set. Tomorrow's first event sets bed-by.
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    final energy = sleepNights.isEmpty && effortContext.sleepSchedule == null
        ? null
        : forecastEnergy(
            day: today,
            nights: sleepNights,
            sleepNeedHours: effortContext.sleepNeedHours,
            schedule: effortContext.sleepSchedule,
            factors: energyFactors,
            tomorrowFirstEvent: ([
              for (final event in events ?? const <_ScheduleEvent>[])
                if (!event.start.isBefore(tomorrow) &&
                    event.start.isBefore(tomorrow.add(const Duration(days: 1))))
                  event.start,
            ]..sort()).firstOrNull,
          );
    final fits = energy == null
        ? const <EnergyFit>[]
        : fitDayToEnergy(forecast: energy, items: items, now: now);
    final clash = fits.where((f) => f.kind == EnergyFitKind.clash).firstOrNull;
    if (energy != null) {
      final evening = !now.isBefore(
        today.add(Duration(minutes: effortContext.wrapUpMinutes)),
      );
      latestEnergy = (
        text: energyContext(
          today: energy,
          fits: fits,
          tomorrow: evening
              ? tomorrowEnergyForecast(
                  tonight: energy,
                  today: today,
                  nights: sleepNights,
                  schedule: effortContext.sleepSchedule,
                )
              : null,
        ),
        at: now,
      );
    }
    final opening = nextDayOpening(now, [
      for (final event in events ?? const <_ScheduleEvent>[])
        AgendaItem(event.title, event.start, event.end),
      for (final priority in timed)
        if (!priority.completed)
          AgendaItem(
            priority.title,
            priority.sourceStart!,
            priority.timelineEnd!,
          ),
    ]);
    final nowFraction =
        now.difference(from).inMinutes / until.difference(from).inMinutes;
    // Activity by the server's rules, so today matches the usual it's
    // compared with (effort.byHour places activity when it happened).
    final physical = physicalSoFar(
      workoutPoints: effort.workoutSoFar,
      healthMinutes: healthMinutes,
      calories: calories,
      usualCalories: effortContext.usualCalories,
      stepsByHour: _todayStepsByHour,
      usualStepsByHour: effortContext.usualStepsByHour,
    );
    final effortSoFar = effort.soFar - effort.workoutSoFar + physical;
    final soFar = effortSoFarWord(
      soFar: effortSoFar,
      now: now,
      pastByHour: effortContext.pastByHour,
    );
    final usualByNow = usualEffortByNow(
      now: now,
      pastByHour: effortContext.pastByHour,
    );
    // Why Effort is what it is: what each item took, and activity.
    // [words]: words view, with states instead of numbers.
    void showEffort({bool words = false}) {
      final result = effortBreakdown(
        now: now,
        from: from,
        until: until,
        wrapUp: today.add(Duration(minutes: effortContext.wrapUpMinutes)),
        items: items,
        untimedDone: untimedDone,
        physical: physical,
      );
      final mental = result.total - physical;
      showScoreBreakdown(
        context,
        kicker: 'Effort so far',
        history: const ScoreHistory(kind: ScoreHistoryKind.effort),
        empty: 'Nothing has taken effort yet today.',
        score: result.total.round(),
        summary: words ? 'For this time of day' : soFar,
        words: words
            ? (
                word: soFar,
                tone: soFar.startsWith('Heavier')
                    ? BriefTone.low
                    : soFar.startsWith('Lighter')
                    ? BriefTone.good
                    : BriefTone.usual,
              )
            : null,
        sections: [
          (
            heading: words ? 'Your schedule' : 'Schedule · ${mental.round()}',
            rows: result.mental,
          ),
          (
            heading: words ? 'Your activity' : 'Activity · ${physical.round()}',
            rows: [
              if (physical > 0)
                BreakdownRow(
                  'Workouts and exercise',
                  words
                      ? 'Extra calories count when there\'s no exercise'
                      : 'Extra calories count when there\'s no exercise · '
                            'up to 25 a day',
                  points: physical,
                ),
            ],
          ),
        ],
        footer:
            'Schedule is what your events and priorities took, each on its '
            'own, with back-to-backs and long runs on their own line. Tap an '
            'event to change its type.',
      );
    }

    final ahead = effort.aheadMinutes > 0
        ? _effortStat(
            'Still ahead',
            '${_durationLabel(Duration(minutes: effort.aheadMinutes))} planned',
            [
              switch (effort.aheadLevel) {
                DayLoadLevel.heavy => 'Mostly heavy',
                DayLoadLevel.focused => 'Mostly focused',
                _ => 'Mostly light',
              },
              if (effort.nextStart case final next?)
                'next ${DateFormat.jm().format(next).replaceAll(':00', '')}',
            ].join(' · '),
          )
        : FutureBuilder<({int minutes, DateTime? first})?>(
            future: _getTomorrowPlanFuture(today),
            builder: (context, snapshot) {
              final plan = snapshot.data;
              return _effortStat(
                'Tomorrow',
                plan == null
                    ? snapshot.connectionState == ConnectionState.done
                          ? 'Couldn\'t load'
                          : '…'
                    : plan.minutes == 0
                    ? 'Nothing planned yet'
                    : '${_durationLabel(Duration(minutes: plan.minutes))} planned',
                plan?.first == null
                    ? null
                    : 'First at ${DateFormat.jm().format(plan!.first!)}',
              );
            },
          );

    return _card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Selector<ThemeController, bool>(
              selector: (_, c) => c.showScoreNumbers,
              // Numbers: Effort so far on a bar against your usual by now.
              // Words: the word beside what's still ahead.
              builder: (context, showNumbers, _) => showNumbers
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          onTap: showEffort,
                          borderRadius: BorderRadius.circular(12),
                          child: _effortSoFarBar(
                            total: effortSoFar,
                            physical: physical,
                            usual: usualByNow,
                            word: soFar,
                          ),
                        ),
                        Divider(height: 24, color: colors.border),
                        ahead,
                      ],
                    )
                  : IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: () => showEffort(words: true),
                              borderRadius: BorderRadius.circular(12),
                              child: _effortStat(
                                'So far',
                                soFar,
                                'See what it took ›',
                              ),
                            ),
                          ),
                          VerticalDivider(width: 24, color: colors.border),
                          Expanded(child: ahead),
                        ],
                      ),
                    ),
            ),
            if (energy != null) ...[
              const SizedBox(height: 12),
              EnergySleepLine(
                forecast: energy,
                onTap: () => showEnergyForecastSheet(context, energy),
              ),
            ] else ...[
              // No sleep tracked and no usual times: say what draws the
              // energy line instead of leaving it out unexplained.
              const SizedBox(height: 12),
              EnergyLineInvite(
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const SleepPreferencesScreen(),
                    ),
                  );
                  if (mounted) _refreshHomeCalendarCards();
                },
              ),
            ],
            const SizedBox(height: 16),
            SizedBox(
              // Unfolded, Your day has a pane to itself.
              height: DuoPose.of(context).twoPane ? 130 : 60,
              child: LayoutBuilder(
                builder: (context, constraints) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (var i = 0; i < effort.hours.length; i++) ...[
                          if (i > 0) const SizedBox(width: 5),
                          Expanded(
                            // On unfold the hours rise in turn.
                            child: DuoUnfoldIn.rise(
                              order: i / effort.hours.length,
                              child: _effortBar(
                                hour: effort.hours[i],
                                scored: scored,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (energy != null)
                      Positioned.fill(
                        child: EnergyCurve(
                          forecast: energy,
                          from: from,
                          until: until,
                          drawIn: true,
                          now: DateTime.now(),
                        ),
                      ),
                    if (nowFraction >= 0 && nowFraction <= 1)
                      Positioned(
                        left: constraints.maxWidth * nowFraction - 1,
                        top: -4,
                        bottom: -4,
                        child: IgnorePointer(
                          child: Container(
                            width: 2,
                            decoration: BoxDecoration(
                              color: colors.textPrimary.withValues(alpha: .8),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < effort.hours.length; i++) ...[
                  if (i > 0) const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      i % 3 == 0
                          ? _shortHour(from.add(Duration(hours: i)).hour)
                          : '',
                      maxLines: 1,
                      overflow: TextOverflow.visible,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                // Only what the bars above actually show.
                for (final (label, color, outlined, shown) in [
                  for (final level in const [
                    DayLoadLevel.light,
                    DayLoadLevel.focused,
                    DayLoadLevel.heavy,
                  ])
                    (
                      '${level.name[0].toUpperCase()}${level.name.substring(1)}',
                      _loadColor(level),
                      false,
                      effort.hours.any((h) => dayLoadLevel(h.done) == level),
                    ),
                  (
                    'Workout',
                    _workoutTeal,
                    false,
                    effort.hours.any((h) => h.workout > 0),
                  ),
                  (
                    'Ahead',
                    accentPurple,
                    true,
                    effort.hours.any((h) => h.ahead > 0),
                  ),
                ])
                  if (shown)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: outlined ? null : color,
                            border: outlined
                                ? Border.all(color: color, width: 1.5)
                                : null,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.textSecondary,
                          ),
                        ),
                      ],
                    ),
              ],
            ),
            if (energy != null) ...[
              const SizedBox(height: 12),
              EnergyChips(
                forecast: energy,
                onTap: () => showEnergyForecastSheet(context, energy),
              ),
              if (clash != null) ...[
                const SizedBox(height: 8),
                Text(
                  energyClashText(
                    title: clash.item.event.title,
                    start: clash.item.event.start,
                    phase: clash.phase,
                  ),
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
              ],
            ],
            if (events == null) ...[
              const SizedBox(height: 6),
              // No calendar: open Connections in Settings from here.
              Align(
                alignment: Alignment.centerLeft,
                child: _insightAction(
                  'Connect a calendar to include your events',
                  () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SettingsScreen(),
                      ),
                    );
                    if (mounted) _refreshHomeCalendarCards();
                  },
                ),
              ),
            ],
            Divider(height: 28, color: colors.border),
            _openingRow(opening),
          ],
        ),
      ),
    );
  }

  static const _workoutTeal = Color(0xFF5DCAA5);

  Widget _effortStat(String label, String value, String? detail) {
    final colors = context.vivordoColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 13, color: colors.textSecondary),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: colors.textPrimary,
          ),
        ),
        if (detail != null) ...[
          const SizedBox(height: 2),
          Text(
            detail,
            style: TextStyle(fontSize: 12, color: colors.textSecondary),
          ),
        ],
      ],
    );
  }

  /// Effort so far as a number and a bar, schedule then activity, with a
  /// tick at your usual by now (none while still learning it).
  Widget _effortSoFarBar({
    required double total,
    required double physical,
    required double? usual,
    required String word,
  }) {
    final colors = context.vivordoColors;
    // Room past whichever is bigger, so neither the bar nor the tick sits
    // at the very end.
    final scale = math.max(20.0, math.max(total, usual ?? 0) * 1.25);
    final mental = math.max(0.0, total - physical);
    final caption = TextStyle(fontSize: 12, color: colors.textSecondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                'Effort so far',
                style: TextStyle(fontSize: 13, color: colors.textSecondary),
              ),
            ),
            Text(
              '${total.round()}',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 10,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: colors.cardMuted,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                  // On unfold the bar fills from the left.
                  DuoUnfoldIn.wipe(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: Row(
                        children: [
                          Container(
                            width: width * mental / scale,
                            color: accentPurple,
                          ),
                          Container(
                            width: width * physical / scale,
                            color: _exerciseGreen,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (usual != null)
                    Positioned(
                      left: width * usual / scale - 1,
                      top: -4,
                      bottom: -4,
                      child: Container(
                        width: 2,
                        decoration: BoxDecoration(
                          color: colors.textPrimary,
                          borderRadius: BorderRadius.circular(1),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              // A square in each part's bar colour, like the legend below,
              // says which is which.
              child: Wrap(
                spacing: 12,
                children: [
                  for (final (label, value, color) in [
                    ('Schedule', mental, accentPurple),
                    if (physical > 0) ('Activity', physical, _exerciseGreen),
                  ])
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '$label: ${value.round()}',
                            style: caption,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (usual != null)
              Flexible(
                child: Text(
                  'usual by now: ${usual.round()}',
                  textAlign: TextAlign.right,
                  style: caption,
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '$word ›',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: colors.textPrimary,
          ),
        ),
      ],
    );
  }

  static String _shortHour(int hour) =>
      '${hour % 12 == 0 ? 12 : hour % 12}${hour < 12 ? 'a' : 'p'}';

  Color _loadColor(DayLoadLevel level) => switch (level) {
    DayLoadLevel.none => context.vivordoColors.cardMuted,
    DayLoadLevel.light => _exerciseGreen.withValues(alpha: .55),
    DayLoadLevel.focused => accentPurple.withValues(alpha: .55),
    DayLoadLevel.heavy => const Color(0xFFF97316),
  };

  /// One hour's bar: workouts (teal) and what happened (solid, by level)
  /// at the bottom, what's still planned (outlined) on top, and a dot for
  /// each untimed priority ticked off. Tapping opens the hour's heaviest
  /// calendar event.
  Widget _effortBar({
    required EffortHour hour,
    required List<_ScoredReachableEvent> scored,
  }) {
    final colors = context.vivordoColors;
    final hourEnd = hour.start.add(const Duration(hours: 1));
    final top =
        (scored
                .where(
                  (e) =>
                      e.input.start.isBefore(hourEnd) &&
                      e.input.end.isAfter(hour.start),
                )
                .toList()
              ..sort((a, b) => b.score.score.compareTo(a.score.score)))
            .firstOrNull;
    final total = hour.workout + hour.done + hour.ahead;
    // Scale down when the parts add up to more than a full bar.
    final scale = total > 100 ? 100 / total : 1.0;
    final doneLevel = dayLoadLevel(hour.done);
    final label = [
      if (hour.done > 0) '${doneLevel.name} so far',
      if (hour.workout > 0) 'workout',
      if (hour.ahead > 0) '${dayLoadLevel(hour.ahead).name} still planned',
      if (hour.ticks > 0) '${hour.ticks} priority done',
    ];
    Widget part(double value, {Color? fill, Color? outline}) => Flexible(
      flex: (value * scale * 10).round().clamp(1, 1000),
      child: Container(
        decoration: BoxDecoration(
          color: fill,
          border: outline == null
              ? null
              : Border.all(color: outline, width: 1.5),
          borderRadius: BorderRadius.circular(5),
        ),
      ),
    );
    return Semantics(
      label:
          '${DateFormat.j().format(hour.start)}, ${label.isEmpty ? 'open' : label.join(', ')}',
      button: top != null,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: top == null ? null : () => _showReachableEventSummary(top.event),
        child: Column(
          children: [
            Expanded(
              child: total <= 0
                  ? Align(
                      alignment: Alignment.bottomCenter,
                      child: FractionallySizedBox(
                        heightFactor: .08,
                        widthFactor: 1,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: _loadColor(DayLoadLevel.none),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    )
                  : Align(
                      alignment: Alignment.bottomCenter,
                      child: FractionallySizedBox(
                        heightFactor: (total * scale / 100).clamp(.18, 1.0),
                        widthFactor: 1,
                        child: Column(
                          verticalDirection: VerticalDirection.up,
                          children: [
                            if (hour.workout > 0)
                              part(hour.workout, fill: _workoutTeal),
                            if (hour.done > 0)
                              part(hour.done, fill: _loadColor(doneLevel)),
                            if (hour.ahead > 0)
                              part(
                                hour.ahead,
                                outline: accentPurple.withValues(alpha: .75),
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
            if (hour.ticks > 0)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Icon(
                  CupertinoIcons.checkmark_circle_fill,
                  size: 9,
                  color: colors.textSecondary,
                ),
              )
            else
              const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Future<_EffortContext> _getEffortContextFuture(DateTime day) {
    if (_effortContextFuture != null &&
        DateUtils.isSameDay(_effortContextDate, day)) {
      return _effortContextFuture!;
    }
    _effortContextDate = day;
    return _effortContextFuture = _loadEffortContext(day);
  }

  /// Today's in-app workouts, the user's end-of-day time, and earlier days'
  /// hour-by-hour Effort (scores_daily, last 28 days) for "So far".
  Future<_EffortContext> _loadEffortContext(DateTime day) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return const _EffortContext();
    final user = FirebaseFirestore.instance.collection('users').doc(uid);
    final dayStart = DateUtils.dateOnly(day);
    try {
      final [workouts, scores, profile, todayScores] = await Future.wait([
        user
            .collection('workouts')
            .where(
              'startedAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(dayStart),
            )
            .where(
              'startedAt',
              isLessThan: Timestamp.fromDate(
                dayStart.add(const Duration(days: 1)),
              ),
            )
            .get(),
        user
            .collection('scores_daily')
            .where(
              FieldPath.documentId,
              isGreaterThanOrEqualTo: localDayKey(
                DateTime(day.year, day.month, day.day - 28),
              ),
            )
            .where(FieldPath.documentId, isLessThan: localDayKey(day))
            .get(),
        user.get(),
        user.collection('scores_daily').doc(localDayKey(day)).get(),
      ]);
      final preferences =
          (profile as DocumentSnapshot<Map<String, dynamic>>)
                  .data()?['preferences']
              as Map?;
      final wrapUp = preferences?['dayWrapUpMinutes'];
      return _EffortContext(
        sleepSchedule: SleepSchedule.fromPreferences(preferences),
        // Today's need, else the latest one, so it isn't 8 h before last
        // night's sleep syncs; null while it's still the placeholder.
        sleepNeedHours: latestSleepNeed({
          for (final doc
              in (scores as QuerySnapshot<Map<String, dynamic>>).docs)
            doc.id: doc.data(),
          localDayKey(day):
              ?(todayScores as DocumentSnapshot<Map<String, dynamic>>).data(),
        }),
        wrapUpMinutes: wrapUp is int ? wrapUp : kDefaultDayWrapUpMinutes,
        workouts: [
          for (final doc
              in (workouts as QuerySnapshot<Map<String, dynamic>>).docs)
            if (doc.data()['startedAt'] case final Timestamp start)
              (
                start: start.toDate(),
                end:
                    (doc.data()['completedAt'] as Timestamp?)?.toDate() ??
                    start.toDate().add(
                      Duration(
                        seconds:
                            (((doc.data()['durationMinutes'] as num?) ?? 0) *
                                    60)
                                .round(),
                      ),
                    ),
                intensity: workoutIntensity(
                  [
                    doc.data()['activityName'],
                    doc.data()['activityCategory'],
                    for (final e
                        in (doc.data()['exercises'] as List? ?? const []))
                      if (e is Map) e['category'],
                  ].whereType<String>().join(' '),
                ),
              ),
        ],
        pastByHour: {
          for (final doc in scores.docs)
            if (doc.data()['effort'] case {
              'version': 1,
              'byHour': final List byHour,
            })
              ?DateTime.tryParse(doc.id): byHour.whereType<num>().toList(),
        },
        usualCalories:
            [
                  todayScores.data(),
                  for (final doc in scores.docs.reversed) doc.data(),
                ]
                .map((d) => (d?['effort'] as Map?)?['usualCalories'])
                .whereType<num>()
                .firstOrNull
                ?.toDouble(),
        usualStepsByHour:
            [
                  todayScores.data(),
                  for (final doc in scores.docs.reversed) doc.data(),
                ]
                .map((d) => (d?['effort'] as Map?)?['usualStepsByHour'])
                .whereType<List>()
                .firstOrNull,
      );
    } catch (error) {
      debugPrint('Home Effort context failed: $error');
      return const _EffortContext();
    }
  }

  Future<({int minutes, DateTime? first})?> _getTomorrowPlanFuture(
    DateTime today,
  ) {
    // A failed load is retried after a minute instead of kept all day.
    final failedLongAgo =
        _tomorrowPlanFailedAt != null &&
        DateTime.now().difference(_tomorrowPlanFailedAt!) >
            const Duration(minutes: 1);
    if (_tomorrowPlanFuture != null &&
        DateUtils.isSameDay(_tomorrowPlanDate, today) &&
        !failedLongAgo) {
      return _tomorrowPlanFuture!;
    }
    _tomorrowPlanDate = today;
    _tomorrowPlanFailedAt = null;
    return _tomorrowPlanFuture = _loadTomorrowPlan(today).then((plan) {
      if (plan == null) _tomorrowPlanFailedAt = DateTime.now();
      return plan;
    });
  }

  /// Tomorrow's planned time (calendar events and timed priorities, overlaps
  /// counted once) and its first start, for the evening's "Tomorrow".
  Future<({int minutes, DateTime? first})?> _loadTomorrowPlan(
    DateTime today,
  ) async {
    final start = DateTime(today.year, today.month, today.day + 1);
    final end = DateTime(today.year, today.month, today.day + 2);
    // Calendars and priorities are read at once, not one after another;
    // any failure (or 15 s without an answer) shows as unavailable.
    Future<List<(DateTime, DateTime)>> calendar() async {
      if (!await CalendarService.isAnyConnected()) return [];
      final events = await CalendarService.getEventsBetween(start, end);
      // Free events count once a type is picked for them.
      await CalendarCognitiveLoadService.loadChosenTypes();
      return [
        for (final event in events)
          if (event.start?.dateTime?.toLocal() case final s?)
            if (event.end?.dateTime?.toLocal() case final e?)
              if (event.status != 'cancelled' &&
                  (event.transparency != 'transparent' ||
                      CalendarCognitiveLoadService.hasChosenType(
                        event.summary,
                      )) &&
                  !(event.attendees?.any(
                        (a) => a.self == true && a.responseStatus == 'declined',
                      ) ??
                      false))
                (s, e),
      ];
    }

    Future<List<(DateTime, DateTime)>> priorities() async => [
      for (final priority in await DailyPriorityService.forDay(
        start,
        includeCompleted: false,
        source: Source.serverAndCache,
      ))
        if (!priority.isAllDay &&
            priority.sourceStart != null &&
            DateUtils.isSameDay(priority.sourceStart, start))
          (priority.sourceStart!, priority.timelineEnd!),
    ];
    final List<(DateTime, DateTime)> intervals;
    try {
      intervals = [
        for (final part in await Future.wait([
          calendar(),
          priorities(),
        ]).timeout(const Duration(seconds: 15)))
          ...part,
      ];
    } catch (error) {
      debugPrint('Home tomorrow plan failed: $error');
      return null;
    }
    final clipped = [
      for (final (s, e) in intervals)
        if (e.isAfter(start) && s.isBefore(end))
          (s.isBefore(start) ? start : s, e.isAfter(end) ? end : e),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    var minutes = 0;
    DateTime? coveredUntil;
    for (final (s, e) in clipped) {
      final from = coveredUntil != null && coveredUntil.isAfter(s)
          ? coveredUntil
          : s;
      if (e.isAfter(from)) minutes += e.difference(from).inMinutes;
      if (coveredUntil == null || e.isAfter(coveredUntil)) coveredUntil = e;
    }
    return (minutes: minutes, first: clipped.firstOrNull?.$1);
  }

  Widget _openingRow(({DateTime start, DateTime? end, String? next})? opening) {
    final colors = context.vivordoColors;
    final time = DateFormat.jm();
    final String title;
    final String detail;
    if (opening == null) {
      title = 'No openings left today';
      detail = 'Nothing free for 30 minutes or more.';
    } else if (opening.end == null) {
      title = 'Open from ${time.format(opening.start)}';
      detail = 'Free for the rest of today';
    } else {
      final end = opening.end!;
      title = 'Open ${time.format(opening.start)} – ${time.format(end)}';
      final span = _durationLabel(end.difference(opening.start));
      detail = opening.next == null ? span : '$span · then ${opening.next}';
    }
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: opening == null ? colors.border : _exerciseGreen,
            shape: BoxShape.circle,
            boxShadow: [
              if (opening != null)
                BoxShadow(
                  color: _exerciseGreen.withValues(alpha: .18),
                  spreadRadius: 5,
                ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ],
          ),
        ),
        if (opening != null) ...[
          const SizedBox(width: 10),
          FilledButton(
            onPressed: () => _planOpening(opening.start, opening.end),
            style: FilledButton.styleFrom(
              backgroundColor: accentPurple,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              minimumSize: const Size(0, 38),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              textStyle: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            child: const Text('Plan it'),
          ),
        ],
      ],
    );
  }

  /// Same Priority / Event sheet and saving as My Day's openings.
  Future<void> _planOpening(DateTime start, DateTime? end) async {
    final result = await showPlanSlotSheet(context, start: start, end: end);
    if (!mounted) return;
    try {
      switch (result) {
        case PriorityDraft draft:
          final warning = await savePriorityDraft(draft);
          _showHomeCalendarMessage(warning ?? 'Priority added.');
          if (draft.addToCalendar) _refreshHomeCalendarCards();
        case CalendarEventDraft draft:
          final message = await saveEventDraft(draft);
          _refreshHomeCalendarCards();
          _showHomeCalendarMessage(message);
      }
    } catch (error) {
      debugPrint('Plan opening save failed: $error');
      _showHomeCalendarMessage(
        result is PriorityDraft
            ? "Couldn't add the priority. Try again."
            : "Couldn't add the event. Try again.",
        error: true,
      );
    }
  }

  Widget _buildInsights({
    required double? sleepHours,
    required bool hasHeartRate,
  }) {
    final todayStart = DateUtils.dateOnly(DateTime.now());
    final divider = Divider(height: 1, color: context.vivordoColors.border);
    final schedule = FutureBuilder<List<_ScheduleEvent>?>(
      future: _getScheduleEventsFuture(todayStart),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Column(
            children: [
              const HomeInsightRow(
                icon: CupertinoIcons.calendar,
                color: Color(0xFF007AFF),
                title: 'Reviewing your schedule',
                subtitle: 'Checking today’s calendar load for useful timing.',
              ),
              divider,
            ],
          );
        }
        final events = snapshot.data;
        if (events == null) return const SizedBox.shrink();
        final insight = _buildScheduleInsight(events, todayStart);
        return Column(
          children: [
            HomeInsightRow(
              icon: insight.icon,
              color: insight.color,
              title: insight.title,
              subtitle: insight.subtitle,
            ),
            divider,
          ],
        );
      },
    );
    final rows = <Widget>[
      if (sleepHours != null)
        HomeInsightRow(
          icon: CupertinoIcons.moon_fill,
          color: accentPurple,
          title: _getSleepInsightTitle(sleepHours),
          subtitle: '${hoursMinutes(sleepHours)} of sleep recorded',
        ),
      // No heart rate on record: nothing for the past hour to summarize.
      if (hasHeartRate)
        HourlyHeartInsightCard(key: _hourlyHeartKey, isActive: widget.isActive),
      if (sleepHours == null && !hasHeartRate)
        HomeInsightRow(
          icon: CupertinoIcons.info,
          color: textGrey,
          title: 'No sleep or heart data yet',
          subtitle:
              'A watch or ring synced to Apple Health, or a heart scan, adds '
              'these.',
          actions: [
            _insightAction(
              'Connect Health',
              () => _push(const SettingsScreen()),
            ),
            if (widget.onScanTap case final onScan?)
              _insightAction('Take a heart scan', onScan),
          ],
        ),
    ];
    return _card(
      child: Column(
        children: [
          schedule,
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) divider,
            rows[i],
          ],
        ],
      ),
    );
  }

  /// Today's timed Google and Outlook events, or null when no calendar is
  /// connected.
  Future<List<_ScheduleEvent>?> _getScheduleEventsFuture(DateTime todayStart) {
    if (_scheduleEventsFuture != null &&
        DateUtils.isSameDay(_scheduleEventsDate, todayStart)) {
      return _scheduleEventsFuture!;
    }

    _scheduleEventsDate = todayStart;
    _scheduleEventsFuture = _loadScheduleEvents(todayStart);
    return _scheduleEventsFuture!;
  }

  Future<List<_ScheduleEvent>?> _loadScheduleEvents(DateTime todayStart) async {
    final todayEnd = todayStart.add(const Duration(days: 1));
    final events = <_ScheduleEvent>[];

    bool signedIn = false;
    try {
      signedIn = await CalendarService.isAnyConnected().timeout(
        const Duration(seconds: 5),
        onTimeout: () => false,
      );
    } catch (_) {
      signedIn = false;
    }
    if (!signedIn) return null;

    try {
      final calendarEvents = await _getReachableWindowEventsFuture(todayStart);
      events.addAll(
        calendarEvents.where((event) => event.status != 'cancelled').map((
          event,
        ) {
          final start = event.start?.dateTime?.toLocal();
          final end = event.end?.dateTime?.toLocal();
          if (start == null || end == null) return null;
          return _ScheduleEvent(
            title: event.summary?.trim().isNotEmpty == true
                ? event.summary!.trim()
                : 'Calendar event',
            start: start,
            end: end,
            key: CalendarService.eventKey(event),
          );
        }).whereType<_ScheduleEvent>(),
      );
    } catch (e) {
      debugPrint('Schedule insight calendar load failed: $e');
    }

    final todayEvents = events.where((event) {
      return event.start.isBefore(todayEnd) && event.end.isAfter(todayStart);
    }).toList()..sort((a, b) => a.start.compareTo(b.start));

    return todayEvents;
  }

  _ScheduleInsight _buildScheduleInsight(
    List<_ScheduleEvent> events,
    DateTime todayStart,
  ) {
    if (events.isEmpty) {
      return const _ScheduleInsight(
        icon: CupertinoIcons.calendar_badge_plus,
        color: greenColor,
        title: 'Light schedule today',
        subtitle:
            'No calendar events found today. This is a good window for focus, recovery, or goal progress.',
      );
    }

    final workStart = DateTime(
      todayStart.year,
      todayStart.month,
      todayStart.day,
      9,
    );
    final workEnd = DateTime(
      todayStart.year,
      todayStart.month,
      todayStart.day,
      17,
    );

    DateTime clampStart(DateTime value) =>
        value.isBefore(workStart) ? workStart : value;
    DateTime clampEnd(DateTime value) =>
        value.isAfter(workEnd) ? workEnd : value;

    int scheduledMinutes = 0;
    int afternoonEvents = 0;
    _ScheduleEvent? longestEvent;

    for (final event in events) {
      final clippedStart = clampStart(event.start);
      final clippedEnd = clampEnd(event.end);
      if (clippedEnd.isAfter(clippedStart)) {
        scheduledMinutes += clippedEnd.difference(clippedStart).inMinutes;
      }
      if (event.start.hour >= 12) afternoonEvents++;
      if (longestEvent == null || event.duration > longestEvent.duration) {
        longestEvent = event;
      }
    }

    var tightTransitions = 0;
    for (var i = 1; i < events.length; i++) {
      final gap = events[i].start.difference(events[i - 1].end).inMinutes;
      if (gap >= 0 && gap <= 15) tightTransitions++;
    }

    final scheduledLabel = _durationLabel(Duration(minutes: scheduledMinutes));
    final eventWord = events.length == 1 ? 'event' : 'events';

    if (tightTransitions >= 2) {
      return _ScheduleInsight(
        icon: CupertinoIcons.calendar_badge_minus,
        color: orangeColor,
        title: 'Back-to-back schedule block',
        subtitle:
            'You have ${events.length} $eventWord with tight transitions. Protect a short reset before the busiest block.',
      );
    }

    if (scheduledMinutes >= 240 || events.length >= 5) {
      return _ScheduleInsight(
        icon: CupertinoIcons.calendar,
        color: orangeColor,
        title: 'Heavy day ahead',
        subtitle:
            '$scheduledLabel is scheduled between 9 AM and 5 PM. Keep one recovery window open if you can.',
      );
    }

    if (afternoonEvents >= 3) {
      return _ScheduleInsight(
        icon: CupertinoIcons.sun_max_fill,
        color: const Color(0xFFFF9500),
        title: 'Busy afternoon ahead',
        subtitle:
            'Most of today’s calendar load is later in the day. Use the morning for focused or important work.',
      );
    }

    final longest = longestEvent;
    if (longest != null && longest.duration.inMinutes >= 90) {
      return _ScheduleInsight(
        icon: CupertinoIcons.timer,
        color: const Color(0xFF007AFF),
        title: 'Long calendar block today',
        subtitle:
            '${longest.title} runs ${_durationLabel(longest.duration)}. Plan a quick decompression break afterward.',
      );
    }

    return _ScheduleInsight(
      icon: CupertinoIcons.calendar,
      color: const Color(0xFF007AFF),
      title: 'Balanced schedule today',
      subtitle:
          'You have ${events.length} $eventWord today. Your calendar load looks manageable if you keep small buffers between tasks.',
    );
  }

  String _durationLabel(Duration duration) {
    final minutes = duration.inMinutes;
    if (minutes >= 60) {
      final hours = minutes ~/ 60;
      final remainder = minutes % 60;
      return remainder == 0 ? '${hours}h' : '${hours}h ${remainder}m';
    }
    return '${minutes}m';
  }

  Future<void> _showReachableEventSummary(gcal.Event event) async {
    final start = event.start?.dateTime?.toLocal() ?? event.start?.date;
    final end = event.end?.dateTime?.toLocal() ?? event.end?.date;
    if (start == null || end == null) return;
    final action = await showCalendarEventSummarySheet(
      context,
      event: CalendarEventSummaryData(
        title: event.summary ?? 'Untitled event',
        start: start,
        end: end,
        isAllDay: event.start?.dateTime == null,
        isRecurring:
            event.recurringEventId != null ||
            event.recurrence?.isNotEmpty == true,
        color: CalendarService.isOutlook(event)
            ? const Color(0xFFF4A62A)
            : const Color(0xFF4285F4),
        calendarName: CalendarService.isOutlook(event)
            ? 'Outlook'
            : 'Google Calendar',
        canEdit: true,
        typeEvent: CalendarCognitiveEvent.fromCalendar(event),
        seriesKey: seriesKeyFor(event.recurringEventId),
      ),
    );
    if (!mounted || action == null) return;
    if (action == CalendarEventSummaryAction.edit) {
      await _editReachableEvent(event);
      return;
    }
    final scope = await confirmEventDelete(
      context,
      title: event.summary ?? 'Untitled event',
      repeating: event.recurringEventId != null,
    );
    if (scope == null || !mounted) return;
    try {
      await CalendarService.deleteEvent(event, scope: scope);
      if (!mounted) return;
      _refreshHomeCalendarCards();
      _showHomeCalendarMessage('Event deleted.');
    } catch (error) {
      debugPrint('Delete calendar event failed: $error');
      if (mounted) {
        _showHomeCalendarMessage(
          "Couldn't delete the event. Try again.",
          error: true,
        );
      }
    }
  }

  Future<void> _editReachableEvent(gcal.Event event) async {
    final result = await showEditCalendarEventSheet(context, event: event);
    if (result == null || !mounted) return;
    try {
      if (result.action == CalendarEventEditAction.delete) {
        await CalendarService.deleteEvent(event, scope: result.scope);
      } else {
        final draft = result.draft!;
        await CalendarService.updateEvent(
          event,
          title: draft.title,
          start: draft.start,
          end: draft.end,
          recurrence: result.recurrenceChanged ? draft.recurrence : null,
          calendarId: draft.calendarId,
          isAllDay: draft.isAllDay,
          allEvents: result.scope == EventScope.allEvents,
        );
      }
      _refreshHomeCalendarCards();
      _showHomeCalendarMessage(
        result.action == CalendarEventEditAction.delete
            ? 'Event deleted.'
            : 'Event updated.',
      );
    } catch (error) {
      debugPrint('Update calendar event failed: $error');
      _showHomeCalendarMessage(
        "Couldn't save the event. Try again.",
        error: true,
      );
    }
  }

  void _refreshHomeCalendarCards() {
    if (!mounted) return;
    setState(() {
      _reachableWindowEventsFuture = null;
      _reachableWindowEventsDate = null;
      _reachableWindowScoresFuture = null;
      _reachableWindowScoresDate = null;
      _scheduleEventsFuture = null;
      _scheduleEventsDate = null;
      _effortContextFuture = null;
      _effortContextDate = null;
      _tomorrowPlanFuture = null;
      _tomorrowPlanDate = null;
    });
  }

  void _showHomeCalendarMessage(String message, {bool error = false}) {
    if (!mounted) return;
    showToast(context, message, kind: error ? ToastKind.error : ToastKind.info);
  }

  String _getSleepInsightTitle(double hours) {
    if (hours >= 8) return 'Excellent sleep last night';
    if (hours >= 7) return 'Good sleep last night';
    if (hours >= 6) return 'Moderate sleep last night';
    return 'Low sleep last night';
  }

  Future<void> _showMoodCheck() async {
    var sliderValue = _currentMoodScore.clamp(0, 100).toDouble();
    final navigator = Navigator.of(context);
    final localizations = MaterialLocalizations.of(context);
    final route = ModalBottomSheetRoute<double>(
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: localizations.scrimLabel,
      barrierOnTapHint: localizations.scrimOnTapHint(
        localizations.bottomSheetLabel,
      ),
      modalBarrierColor: Theme.of(context).bottomSheetTheme.modalBarrierColor,
      sheetAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 220),
        reverseDuration: Duration(milliseconds: 120),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final colors = sheetContext.vivordoColors;
            final label = MetricsService.moodLabelForScore(sliderValue);
            final accent = _moodColorForScore(sliderValue);
            final emoji = _moodEmojiForScore(sliderValue);

            return SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                decoration: BoxDecoration(
                  color: colors.card,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(36),
                    topRight: Radius.circular(36),
                  ),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 44,
                        height: 5,
                        decoration: BoxDecoration(
                          color: accentPurple.withValues(alpha: 0.25),
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        'How are you feeling?',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: colors.textPrimary,
                          letterSpacing: -0.6,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Move the slider to the value that best reflects how you feel right now.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 15,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 28),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 112,
                        height: 112,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: accent.withValues(alpha: 0.28),
                            width: 2,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          emoji,
                          style: const TextStyle(fontSize: 54),
                        ),
                      ),
                      const SizedBox(height: 18),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 160),
                        child: Text(
                          '${sliderValue.round()}',
                          key: ValueKey(sliderValue.round()),
                          style: TextStyle(
                            fontSize: 52,
                            height: 1,
                            fontWeight: FontWeight.w800,
                            color: accent,
                            letterSpacing: -2,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        label,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 24),
                      SliderTheme(
                        data: SliderTheme.of(sheetContext).copyWith(
                          activeTrackColor: accent,
                          inactiveTrackColor: colors.border,
                          thumbColor: accent,
                          overlayColor: accent.withValues(alpha: 0.14),
                          trackHeight: 8,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 13,
                          ),
                        ),
                        child: Slider(
                          value: sliderValue,
                          min: 0,
                          max: 100,
                          divisions: 100,
                          semanticFormatterCallback: (value) =>
                              '${value.round()} out of 100, ${MetricsService.moodLabelForScore(value)}',
                          onChanged: (value) {
                            setSheetState(() => sliderValue = value);
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '0 · Very low',
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              '100 · Excellent',
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 28),
                      SizedBox(
                        width: double.infinity,
                        height: 54,
                        child: FilledButton(
                          onPressed: () {
                            final score = sliderValue.roundToDouble();
                            Navigator.pop(sheetContext, score);
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: accentPurple,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                          ),
                          child: const Text(
                            'Save check-in',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Your mood helps personalize your daily insights.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    final selectedScore = await navigator.push(route);
    // Navigator.pop completes the route result before the closing transition
    // has removed its inherited widgets. Wait for the route itself to finish
    // disposal before rebuilding Home or allowing Firestore to emit a mood
    // update into this subtree.
    await route.completed;
    if (!mounted || selectedScore == null) return;
    await _saveMoodCheckIn(selectedScore);
  }

  Future<void> _saveMoodCheckIn(double score) async {
    final roundedScore = score.clamp(0, 100).roundToDouble();
    final label = MetricsService.moodLabelForScore(roundedScore);

    _pendingMoodSync = null;
    _pendingMoodScoreSync = null;
    _isSavingMood = true;
    if (mounted) {
      setState(() {
        _currentMood = label;
        _currentMoodScore = roundedScore;
      });
    }

    try {
      await MetricsService.saveMoodCheckIn(label, moodScore: roundedScore);
    } catch (error) {
      debugPrint('Mood save failed: $error');
    } finally {
      _isSavingMood = false;
    }
  }

  Color _moodColorForScore(double score) {
    if (score >= 80) return const Color(0xFF22C55E);
    if (score >= 60) return const Color(0xFF34C759);
    if (score >= 40) return const Color(0xFFFF9500);
    if (score >= 20) return accentPurple;
    return const Color(0xFFEF4444);
  }

  String _moodEmojiForScore(double score) {
    if (score >= 80) return '🤩';
    if (score >= 60) return '😊';
    if (score >= 40) return '😐';
    if (score >= 20) return '😔';
    return '😫';
  }
}

class _HomeWorkoutStreakBadge extends StatefulWidget {
  const _HomeWorkoutStreakBadge();

  @override
  State<_HomeWorkoutStreakBadge> createState() =>
      _HomeWorkoutStreakBadgeState();
}

class _HomeWorkoutStreakBadgeState extends State<_HomeWorkoutStreakBadge> {
  late final Stream<List<SavedWorkout>> _workoutsStream;

  @override
  void initState() {
    super.initState();
    _workoutsStream = WorkoutService.watchAll();
  }

  @override
  Widget build(BuildContext context) =>
      VisibleStreamBuilder<List<SavedWorkout>>(
        stream: _workoutsStream,
        builder: (context, snapshot) {
          final streak = WorkoutService.calculateCurrentStreak(
            snapshot.data ?? const [],
          );
          if (streak == 0) return const SizedBox.shrink();
          return Semantics(
            label: '$streak-day workout streak',
            excludeSemantics: true,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    CupertinoIcons.flame_fill,
                    size: 15,
                    color: Colors.orange,
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '$streak',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Colors.orange,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
}

/// What Home's Effort card needs besides the calendar and priorities.
class _EffortContext {
  const _EffortContext({
    this.wrapUpMinutes = kDefaultDayWrapUpMinutes,
    this.workouts = const [],
    this.pastByHour = const {},
    this.usualCalories,
    this.usualStepsByHour,
    this.sleepNeedHours,
    this.sleepSchedule,
  });

  final int wrapUpMinutes;

  /// Your usual sleep times, for the forecast when no sleep is tracked.
  final SleepSchedule? sleepSchedule;

  /// Today's sleep need from the server's Capacity, for the energy forecast.
  final double? sleepNeedHours;
  final List<({DateTime start, DateTime end, double intensity})> workouts;
  final Map<DateTime, List<num>> pastByHour;

  /// The server's usual active calories (today's Effort, else the latest),
  /// for the live "So far" when calories are the activity source.
  final double? usualCalories;

  /// The server's usual steps by each hour (`effort.usualStepsByHour`).
  final List<Object?>? usualStepsByHour;
}

class _ScheduleEvent {
  const _ScheduleEvent({
    required this.title,
    required this.start,
    required this.end,
    this.key,
  });

  final String title;
  final DateTime start;
  final DateTime end;

  /// The Google key a linked priority stores as its `sourceEventKey`.
  final String? key;

  Duration get duration => end.difference(start);
}

class _ScoredReachableEvent {
  const _ScoredReachableEvent({
    required this.event,
    required this.score,
    required this.input,
  });

  final gcal.Event event;
  final CognitiveLoadScore score;
  final CalendarCognitiveEvent input;
}

class _ScheduleInsight {
  const _ScheduleInsight({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
}

/// A value still loading: a soft block that breathes, so the tile reads as
/// on its way and not as empty.
class _LoadingBlock extends StatefulWidget {
  const _LoadingBlock({required this.color});
  final Color color;

  @override
  State<_LoadingBlock> createState() => _LoadingBlockState();
}

class _LoadingBlockState extends State<_LoadingBlock>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween<double>(
      begin: .45,
      end: 1,
    ).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
    child: Container(
      width: 34,
      height: 15,
      margin: const EdgeInsets.only(bottom: 3),
      decoration: BoxDecoration(
        color: widget.color,
        borderRadius: BorderRadius.circular(4),
      ),
    ),
  );
}
