import 'dart:async';
import 'dart:math' as math;
import '../widgets/contextual_insight_bar.dart';
import '../widgets/duo_layout.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../src/services/calendar_cognitive_load_service.dart';
import '../src/services/calendar_service.dart';
import '../src/services/calendar_snapshot_service.dart';
import '../src/services/daily_priority_service.dart';
import '../src/services/day_record_service.dart';
import '../src/services/outlook_calendar_service.dart';
import '../src/utils/back_to_back_events.dart';
import '../src/utils/body_reaction.dart';
import '../src/utils/daily_brief_metrics.dart';
import '../src/utils/daily_brief_analysis.dart';
import '../src/utils/day_agenda.dart';
import '../src/utils/day_effort.dart';
import '../src/utils/day_wrap_up.dart';
import '../src/utils/heart_rate_history.dart';
import '../src/utils/home_day_load.dart';
import '../src/utils/my_day_planning_insight.dart';
import '../src/utils/home_metrics_summary.dart';
import '../widgets/add_calendar_event_sheet.dart';
import 'invites_screen.dart';
import '../widgets/calendar_event_summary_sheet.dart';
import '../widgets/add_priority_sheet.dart';
import '../widgets/score_breakdown_sheet.dart';
import '../widgets/score_history.dart';
import '../src/services/planned_demand_service.dart';
import '../widgets/apple_ui.dart';
import '../widgets/body_reaction_view.dart';
import '../widgets/day_grid.dart';
import '../widgets/day_timeline.dart';
import '../widgets/swipe_to_delete.dart';
import '../widgets/habit_chips.dart';
import '../src/utils/priority_schedule.dart';
import '../widgets/plan_my_day_sheet.dart';
import '../src/services/day_help_log.dart';
import '../widgets/plan_slot_sheet.dart';
import 'journal_screen.dart';
import 'month_calendar_screen.dart';
import 'all_priorities_screen.dart';
import 'profile_screen.dart';
import '../widgets/tomorrow_preview.dart';
import '../widgets/daily_brief_card.dart';
import '../src/utils/owned_stream_snapshot.dart';
import '../src/utils/server_capacity.dart';
import '../src/utils/screen_metric_projection.dart';
import '../src/services/metrics_repository.dart';
import '../src/utils/day_key.dart';
import '../widgets/burnout_card.dart';
import '../widgets/training_load_card.dart';
import '../src/services/weekly_review_service.dart';
import '../src/services/daily_tags_service.dart';
import '../src/services/today_effort_context.dart';
import '../src/utils/energy_factors.dart';
import 'weekly_review_screen.dart';
import '../src/services/home_widget_service.dart';
import '../widgets/meeting_patterns_view.dart';
import '../src/services/meeting_patterns_service.dart';
import '../src/utils/meeting_patterns.dart';
import '../src/utils/training_load_view.dart';
import '../src/utils/burnout_view.dart';
import '../src/utils/day_fixes.dart';
import '../src/utils/plan_my_day.dart';
import '../src/utils/score_breakdown.dart';
import '../src/utils/my_day_alerts.dart';
import '../src/utils/energy_fit.dart';
import '../src/utils/energy_forecast.dart';
import '../src/utils/sleep_schedule.dart';
import '../src/services/wind_down_reminder.dart';
import '../widgets/check_off.dart';
import '../widgets/day_fixes_card.dart';
import '../widgets/energy_forecast_view.dart';

class MyDayScreen extends StatefulWidget {
  const MyDayScreen({
    super.key,
    this.actionsKey,
    this.briefKey,
    this.nowKey,
    this.prioritiesKey,
    this.timelineKey,
    this.tomorrowKey,
  });

  /// Spotlight targets for the My Day tour.
  final Key? actionsKey;
  final Key? briefKey;
  final Key? nowKey;
  final Key? prioritiesKey;
  final Key? timelineKey;
  final Key? tomorrowKey;

  static const purple = Color(0xFF6B5CE7);
  static const background = Color(0xFFF2F2F7);
  static const ink = Color(0xFF17172B);
  static const muted = Color(0xFF85859B);

  @override
  State<MyDayScreen> createState() => _MyDayScreenState();
}

class _MyDayScreenState extends State<MyDayScreen> with WidgetsBindingObserver {
  List<_CalendarEvent> _events = const [];
  List<_CalendarEvent> _tomorrowEvents = const [];

  /// Ratings for today's and tomorrow's events (Claude sorts the ones the
  /// local rules can't, with AI consent), keyed by sourceEventKey.
  Map<String, CognitiveLoadScore> _eventScores = const {};
  int _wrapUpMinutes = kDefaultDayWrapUpMinutes;

  /// Your usual sleep times, for the energy forecast when no sleep is tracked.
  SleepSchedule? _sleepSchedule;

  /// Last night's tags and yesterday's training, for today's forecast.
  List<EnergyFactor> _energyFactors = const [];

  /// `preferences.windDownReminder`: null until asked, then on or off.
  bool? _windDownReminder;

  /// The day the fixes card was hidden with its X (day_fixes/{day}.hidden).
  String? _fixesHiddenDay;

  /// The evening the tomorrow card was hidden with its X (stored as
  /// day_fixes/{tomorrow}.eveningHidden); it comes back as the morning card.
  String? _eveningFixesHiddenDay;

  /// The day "Plan my day" was swiped away, and the priorities it was
  /// hidden for (day_fixes/{day}.planHidden): it comes back tomorrow, or
  /// when a priority without a time is added.
  String? _planHiddenDay;
  Set<String> _planHiddenIds = const {};

  /// The day the fix being applied belongs to, for logging it.
  DateTime? _openFixDay;

  /// Earlier days' fix outcomes (day_fixes, last 4 weeks), for learning
  /// which kinds of fix this person uses.
  List<FixDay> _fixHistory = const [];

  /// "day:kind" already logged as shown, so each logs once a day.
  final _fixesShown = <String>{};
  String? _calendarLoadError;
  int _loadGeneration = 0;
  bool _isLoading = true;

  /// Whether Google or Outlook is connected. Starts true so the prompt
  /// never flashes before the check.
  bool _calendarConnected = true;
  DateTime? _calendarLoadedAt;

  /// Showing the schedule saved on the phone while the live one loads.
  bool _eventsFromSnapshot = false;
  DateTime? _snapshotSavedAt;
  bool _showCompleted = false;
  bool _showEarlier = false;
  Timer? _clockTimer;
  bool _screenActive = false;
  late DateTime _priorityDay;
  final _briefSnapshot = OwnedStreamSnapshot<DailyBriefMetricsSummary>();
  final _capacitySnapshot = OwnedStreamSnapshot<ServerCapacity?>();

  /// The latest settled sleep need in the same scores window, so the brief
  /// and forecast have it before today's Capacity exists (latestSleepNeed).
  double? _sleepNeedHours;
  final _burnoutSnapshot = OwnedStreamSnapshot<BurnoutView?>();
  final _trainingLoadSnapshot = OwnedStreamSnapshot<TrainingLoadView?>();
  final _weeklyReviewSnapshot = OwnedStreamSnapshot<WeeklyReviewCardState?>();

  /// The latest nightly burnout check: it's saved on the day that just
  /// ended, so look back a few days.
  Stream<BurnoutView?> _burnoutStreamFor(DateTime day) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return const Stream.empty();
    return FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('scores_daily')
        .where(
          FieldPath.documentId,
          isGreaterThanOrEqualTo: localDayKey(
            DateTime(day.year, day.month, day.day - 3),
          ),
        )
        .where(FieldPath.documentId, isLessThanOrEqualTo: localDayKey(day))
        .snapshots()
        .map((snapshot) {
          for (final doc in snapshot.docs.reversed) {
            final burnout = doc.data()['burnout'];
            if (burnout is Map<String, dynamic>) {
              return BurnoutView.fromMap(burnout, doc.id);
            }
          }
          return null;
        });
  }

  DailyBriefMetrics? _briefMetrics;

  /// Server Capacity (docs/scores.md §4) for [day], with the 28 days before
  /// it for the "usual" comparison. These are small score documents.
  Stream<ServerCapacity?> _capacityStreamFor(DateTime day) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return const Stream.empty();
    final format = DateFormat('yyyy-MM-dd');
    final dayKey = format.format(day);
    return FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('scores_daily')
        .where(
          FieldPath.documentId,
          isGreaterThanOrEqualTo: format.format(
            DateTime(day.year, day.month, day.day - 28),
          ),
        )
        .where(FieldPath.documentId, isLessThanOrEqualTo: dayKey)
        .snapshots()
        .map((snapshot) {
          final days = {for (final doc in snapshot.docs) doc.id: doc.data()};
          _sleepNeedHours = latestSleepNeed(days);
          return serverCapacityFor(days, dayKey);
        });
  }

  void _connectBriefMetrics(DateTime day) {
    _briefMetrics = null;
    _capacitySnapshot.connect(_capacityStreamFor(day));
    _burnoutSnapshot.connect(_burnoutStreamFor(day));
    _trainingLoadSnapshot.connect(watchTrainingLoad(day));
    _weeklyReviewSnapshot.connectFactory(
      () => WeeklyReviewService.watchCard(
        day,
        // The same shared window as the brief below: no second listener.
        checkIns: (_metricsStreamFor(day) ?? const Stream.empty()).map((w) {
          if (w.error != null && w.days.isEmpty) throw w.error!;
          return w.days[localDayKey(day)]?['morning_check_in'] as Map?;
        }),
      ),
    );
    _loadEnergyFactors(day);
    _loadEffortContext(day);
    final stream = _metricsStreamFor(day);
    _briefSnapshot.connect(
      (stream ?? const Stream<MetricWindow>.empty()).map((snapshot) {
        if (snapshot.error != null && snapshot.days.isEmpty) {
          throw snapshot.error!;
        }
        final metrics = DailyBriefMetrics(
          snapshot.days.entries
              .map((d) => MetricDayEntry(dayKey: d.key, data: d.value))
              .toList(),
          // Only when the listener failed: without metadata updates, a
          // window first read from the cache never reports reaching the
          // server, so the note would stick.
          isFromCache: snapshot.error != null,
        );
        _briefMetrics = metrics;
        _takeHeart(snapshot.days, day);
        final today = snapshot.days[localDayKey(day)];
        _todayActivity = (
          healthMinutes:
              ((today?['exercise_time'] as Map?)?['healthSum'] as num?)
                  ?.toDouble(),
          calories: ((today?['active_calories'] as Map?)?['sum'] as num?)
              ?.toDouble(),
        );
        return metrics.summarize(DateTime.now());
      }),
    );
  }

  void _refreshBriefClock() {
    final metrics = _briefMetrics;
    if (metrics == null || _briefSnapshot.value.hasError) return;
    final summary = metrics.summarize(DateTime.now());
    if (!identical(summary, _briefSnapshot.value.data)) {
      _briefSnapshot.value = AsyncSnapshot.withData(
        _briefSnapshot.value.connectionState,
        summary,
      );
    }
  }

  final _prioritySnapshot = OwnedStreamSnapshot<List<DailyPriority>>();
  final _tomorrowPrioritySnapshot = OwnedStreamSnapshot<List<DailyPriority>>();
  final _habitSnapshot = OwnedStreamSnapshot<List<DailyPriority>>();
  final _templateSnapshot =
      OwnedStreamSnapshot<Map<String, PriorityTemplate>>();
  DateTime get _tomorrow =>
      DateTime(_priorityDay.year, _priorityDay.month, _priorityDay.day + 1);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _priorityDay = DateUtils.dateOnly(DateTime.now());
    _capacitySnapshot.addListener(_onCapacity);
    for (final source in [
      _briefSnapshot,
      _capacitySnapshot,
      _prioritySnapshot,
    ]) {
      source.addListener(_publishCapacityLeft);
    }
    _tomorrowPrioritySnapshot.addListener(_publishCapacityLeft);
    unawaited(_loadReveal());
    _connectBriefMetrics(_priorityDay);
    _connectPriorities();
    _loadTodayEvents();
    unawaited(_loadWrapUp());
    unawaited(_loadFixHistory());
    CalendarService.eventsChanged.addListener(_onEventsChanged);
  }

  bool? _capacityProvisional;

  // The day the brief's morning reveal last played on this device. Until
  // it's been read, no reveal plays.
  static const _revealStorage = FlutterSecureStorage();
  static const _revealKey = 'capacity_reveal_day';
  String? _revealedDay;
  bool _revealLoaded = false;

  Future<void> _loadReveal() async {
    final String? day;
    try {
      day = await _revealStorage.read(key: _revealKey);
    } catch (_) {
      return; // No storage (tests): the brief just shows.
    }
    if (mounted) {
      setState(() {
        _revealedDay = day;
        _revealLoaded = true;
      });
    }
  }

  void _revealDone(String day) {
    setState(() => _revealedDay = day);
    unawaited(
      _revealStorage.write(key: _revealKey, value: day).catchError((_) {}),
    );
  }

  /// With the calendar and priorities, what Effort so far needs (as Home's
  /// Your day counts it): today's workouts and usual calories, and Health's
  /// exercise minutes and active calories so far.
  TodayEffortContext? _effortContext;
  ({double? healthMinutes, double? calories})? _todayActivity;

  /// A light tap when today's Capacity locks in with last night's sleep,
  /// as the number settles on screen. Hidden updates publish when the tab
  /// is shown, so it lands when you see it.
  void _onCapacity() {
    final provisional = _capacitySnapshot.value.data?.provisional;
    if (_capacityProvisional == true && provisional == false && _screenActive) {
      unawaited(HapticFeedback.lightImpact());
    }
    _capacityProvisional = provisional;
  }

  /// Set when the calendar changed while this tab was hidden.
  bool _eventsStale = false;

  /// An event was added, moved or deleted somewhere (Home, Vivordo AI, the
  /// calendar screen): reload now, or when this tab is next shown.
  void _onEventsChanged() {
    if (!mounted) return;
    if (_screenActive) {
      unawaited(_loadTodayEvents());
    } else {
      _eventsStale = true;
    }
  }

  Future<void> _loadWrapUp() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final preferences =
          (await FirebaseFirestore.instance.collection('users').doc(uid).get())
                  .data()?['preferences']
              as Map?;
      final minutes = preferences?['dayWrapUpMinutes'];
      if (!mounted) return;
      setState(() {
        if (minutes is int) _wrapUpMinutes = minutes;
        _sleepSchedule = SleepSchedule.fromPreferences(preferences);
        _windDownReminder = preferences?['windDownReminder'] as bool?;
      });
    } catch (_) {
      // Keeps the 5 PM default.
    }
  }

  CalendarCognitiveEvent _cognitiveInput(_CalendarEvent e) =>
      CalendarCognitiveEvent(
        id: e.sourceEventKey,
        title: e.title,
        description: e.event.description ?? '',
        start: e.start,
        end: e.end,
        attendeeCount: e.attendeeCount,
        isOrganizer: e.event.organizer?.self == true,
        showsAsFree: e.event.transparency == 'transparent',
        isDeclined:
            e.event.attendees?.any(
              (a) => a.self == true && a.responseStatus == 'declined',
            ) ??
            false,
      );

  Future<void> _rateEvents(List<_CalendarEvent> events) async {
    final inputs = [
      for (final e in events)
        if (!e.isAllDay) _cognitiveInput(e),
    ];
    final scores = await CalendarCognitiveLoadService.scoreEvents(
      inputs,
      allowAi: true,
    );
    if (!mounted) return;
    setState(
      () => _eventScores = {
        for (var i = 0; i < inputs.length; i++) inputs[i].id: scores[i],
      },
    );
    if (_heartHistoryDay != null) _updateReactions();
  }

  /// Heart rate for how your body reacted to today's past events: today's
  /// readings (refetched with the schedule, and every 15 minutes) and the two
  /// weeks before (once a day). One-shot reads rather than listeners: these
  /// day documents carry large heart-rate arrays.
  List<HeartRateHistoryReading> _heartToday = const [];
  List<HeartRateHistoryReading> _heartHistory = const [];
  String? _heartHistoryDay;

  /// Today's past events with enough heart rate to judge, by sourceEventKey.
  Map<String, BodyReaction> _reactions = const {};

  /// Repeating meetings' patterns, for the tags on upcoming events.
  MeetingPatterns _patterns = MeetingPatterns.empty;

  Future<void> _loadPatterns() async {
    final loaded = await MeetingPatternsService.load();
    if (mounted) setState(() => _patterns = loaded.patterns);
  }

  /// What each reaction was last saved with (readings and category), so it's
  /// saved again only when late-syncing samples or the event's rating change.
  final _reactionsSaved = <String, String>{};

  /// The brief window's days last read for heart readings.
  Map<String, Map<String, dynamic>>? _heartDays;

  /// Today's heart readings and the [reactionHeartDays] before, from My
  /// Day's own metrics window, which already listens to those days; updated
  /// whenever new heart rate syncs.
  void _takeHeart(Map<String, Map<String, dynamic>> days, DateTime day) {
    if (identical(days, _heartDays) ||
        !DateUtils.isSameDay(day, _priorityDay)) {
      return;
    }
    _heartDays = days;
    final key = localDayKey(day);
    List<HeartRateHistoryReading> of(String id) =>
        (days[id]?[reactionHeartKey] as DayHeartReadings?)?.readings ??
        const [];
    _heartHistory = [
      for (final id
          in (days.keys.where((id) => id.compareTo(key) < 0).toList()..sort()))
        ...of(id),
    ];
    _heartToday = of(key);
    _heartHistoryDay = key;
    if (mounted) _updateReactions();
    if (DateUtils.isSameDay(day, DateTime.now())) {
      unawaited(_catchUpYesterday(day));
    }
  }

  /// The day whose yesterday was last caught up, once per app day.
  static String? _caughtUpFor;

  /// Saves reactions for yesterday's events that ended after My Day was
  /// last open (they're only worked out while it's on screen), so meeting
  /// patterns don't miss a meeting late in the day. Yesterday's readings
  /// are in [_heartHistory] already.
  Future<void> _catchUpYesterday(DateTime today) async {
    final key = localDayKey(today);
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || _caughtUpFor == '$uid:$key') return;
    _caughtUpFor = '$uid:$key';
    final from = DateTime(today.year, today.month, today.day - 1);
    final until = DateTime(today.year, today.month, today.day);
    try {
      final results = await Future.wait([
        FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .collection('event_reactions')
            .doc(localDayKey(from))
            .get(),
        CalendarService.getEventsBetween(from, until),
      ]).timeout(const Duration(seconds: 15));
      final saved =
          (results[0] as DocumentSnapshot<Map<String, dynamic>>).data() ??
          const {};
      final events = (results[1] as List<gcal.Event>)
          .map(_CalendarEvent.fromGoogle)
          .whereType<_CalendarEvent>();
      var added = false;
      for (final e in events) {
        // Declined, free and all-day events: not time you spent in them.
        if (!_cognitiveInput(e).contributesToSchedule ||
            !DateUtils.isSameDay(e.start, from) ||
            looksLikeExercise(e.title) ||
            saved.containsKey(reactionKey(e.sourceEventKey))) {
          continue;
        }
        final reaction = bodyReactionFor(
          start: e.start,
          end: e.end,
          today: _heartHistory,
          history: _heartHistory,
        );
        if (reaction == null) continue;
        await _saveReaction(
          e,
          reaction,
          CalendarCognitiveLoadService.scoreLocally(
            _cognitiveInput(e),
          ).category,
        );
        added = true;
      }
      if (added) MeetingPatternsService.invalidate();
    } catch (error) {
      debugPrint('Could not catch up yesterday\'s event reactions: $error');
    }
  }

  void _updateReactions() {
    final now = DateTime.now();
    final reactions = <String, BodyReaction>{};
    for (final e in _events) {
      // Exercise isn't judged: a raised heart rate there is the point.
      // Declined, free and all-day events aren't time you spent in them.
      if (!_cognitiveInput(e).contributesToSchedule ||
          e.end.isAfter(now) ||
          !DateUtils.isSameDay(e.start, now) ||
          looksLikeExercise(e.title)) {
        continue;
      }
      final reaction = bodyReactionFor(
        start: e.start,
        end: e.end,
        today: _heartToday,
        history: _heartHistory,
      );
      if (reaction == null) continue;
      reactions[e.sourceEventKey] = reaction;
      final category = _categoryOf(e);
      final saved = '${reaction.readings}:$category';
      if (_reactionsSaved[e.sourceEventKey] != saved) {
        _reactionsSaved[e.sourceEventKey] = saved;
        unawaited(_saveReaction(e, reaction, category));
      }
    }
    setState(() => _reactions = reactions);
  }

  /// Per-event history with no titles or calendar IDs (hashed keys only),
  /// for learning which kinds of event you react to. Privacy policy item 18.
  String _categoryOf(_CalendarEvent e) =>
      (_eventScores[e.sourceEventKey] ??
              CalendarCognitiveLoadService.scoreLocally(_cognitiveInput(e)))
          .category;

  Future<void> _saveReaction(
    _CalendarEvent e,
    BodyReaction r,
    String category,
  ) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final series = e.event.recurringEventId;
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('event_reactions')
          .doc(localDayKey(e.start))
          .set({
            reactionKey(e.sourceEventKey): {
              if (series != null) 'series': reactionKey('google:$series'),
              'category': category,
              'guests': e.attendeeCount,
              'minutes': e.end.difference(e.start).inMinutes,
              'startHour': e.start.hour,
              'level': r.level.name,
              'median': r.median.round(),
              'peak': r.peak.round(),
              'usual': r.usualMedian.round(),
              'readings': r.readings,
              'savedAt': FieldValue.serverTimestamp(),
              'v': 1,
            },
          }, SetOptions(merge: true));
    } catch (error) {
      debugPrint('Could not save event reaction: $error');
    }
  }

  /// Rated items for Demand: [events] and the timed priorities on [day]
  /// that aren't linked to one of them.
  List<EffortItem> _effortItems(
    DateTime day,
    List<_CalendarEvent> events,
    List<DailyPriority> priorities,
  ) {
    final keys = {for (final e in events) e.sourceEventKey};
    return [
      for (final e in events)
        if (!e.isAllDay)
          if (_cognitiveInput(e) case final input)
            (
              event: input,
              score:
                  _eventScores[e.sourceEventKey] ??
                  CalendarCognitiveLoadService.scoreLocally(input),
              done: false,
              open: false,
            ),
      for (final p in priorities)
        if (!p.isAllDay &&
            p.sourceStart != null &&
            DateUtils.isSameDay(p.sourceStart, day) &&
            !keys.contains(_linkedKey(p)))
          if (priorityLoadInput(
                id: 'priority:${p.reference.path}',
                title: p.title,
                start: p.sourceStart!,
                end: p.timelineEnd!,
                effort: p.planning['effort'],
              )
              case final input)
            (
              event: input.event,
              score: input.score,
              done: p.completed,
              open: !p.completed,
            ),
    ];
  }

  /// Priorities ticked off on [day] that have no time slot there, for
  /// Effort so far (a linked one counts through its event).
  List<({DateTime doneAt, Object? effort})> _untimedDone(
    DateTime day,
    List<DailyPriority> priorities,
  ) => [
    for (final p in priorities)
      if (p.completed &&
          p.completedAt != null &&
          DateUtils.isSameDay(p.completedAt, day) &&
          _linkedKey(p) == null &&
          (p.isAllDay ||
              p.sourceStart == null ||
              !DateUtils.isSameDay(p.sourceStart, day)))
        (doneAt: p.completedAt!, effort: p.planning['effort']),
  ];

  /// Today's Effort so far as Home's Your day counts it: what events and
  /// priorities took, and activity by the server's rules
  /// ([physicalSoFar]).
  ({double total, double physical}) _effortSoFar(
    DateTime now,
    List<_CalendarEvent> events,
    List<DailyPriority> priorities,
  ) {
    final today = DateUtils.dateOnly(now);
    final day = buildDayEffort(
      now: now,
      from: today,
      until: today.add(const Duration(days: 1)),
      wrapUp: today.add(Duration(minutes: _wrapUpMinutes)),
      items: _effortItems(today, events, priorities),
      untimedDone: _untimedDone(today, priorities),
      workouts: _effortContext?.workouts ?? const [],
    );
    final physical = physicalSoFar(
      workoutPoints: day.workoutSoFar,
      healthMinutes: _todayActivity?.healthMinutes,
      calories: _todayActivity?.calories,
      usualCalories: _effortContext?.usualCalories,
    );
    return (total: day.soFar - day.workoutSoFar + physical, physical: physical);
  }

  /// Today's plan from [now] on, whether it's evening (past the end-of-day
  /// time with nothing timed left: open untimed priorities carry over, so
  /// they count towards tomorrow), and before then today's Capacity as it
  /// stands (docs/scores.md §4): the morning's less the Effort so far. In
  /// the evening [ended] holds how today finished instead; [live] stays
  /// null so the glances don't publish it.
  ({DayEffort day, bool evening, CapacityLeft? live, CapacityLeft? ended})
  _todayPlan(
    DateTime now,
    List<_CalendarEvent> timedEvents,
    List<DailyPriority> priorities,
    int? capacityScore,
  ) {
    final today = DateUtils.dateOnly(now);
    final wrapUp = today.add(Duration(minutes: _wrapUpMinutes));
    final day = buildDayEffort(
      now: now,
      from: today,
      until: today.add(const Duration(days: 1)),
      wrapUp: wrapUp,
      items: _effortItems(today, timedEvents, priorities),
      untimedOpen: _untimedOpen(today, priorities),
    );
    final evening = day.aheadMinutes == 0 && !now.isBefore(wrapUp);
    final state = capacityScore == null
        ? null
        : capacityLeft(
            morning: capacityScore,
            effortSoFar: _effortSoFar(now, timedEvents, priorities).total,
            // Nothing is booked once the day has ended.
            demand: evening ? 0 : day.demand,
          );
    return (
      day: day,
      evening: evening,
      live: evening ? null : state,
      ended: evening ? state : null,
    );
  }

  /// Sends today's live Capacity to the Capacity widget, the Watch and Siri,
  /// which step through the rest of today from it. Runs whenever it can
  /// move (priorities, Capacity, Health, the calendar, the clock), not only
  /// while the brief is on screen; only a live calendar sends it.
  void _publishCapacityLeft() {
    final priorities = _prioritySnapshot.value;
    final now = DateTime.now();
    if (_isLoading ||
        _calendarLoadError != null ||
        !priorities.hasData ||
        priorities.hasError ||
        !DateUtils.isSameDay(_priorityDay, now)) {
      return;
    }
    // Tomorrow's plan too, for the Live Activity's morning start.
    final tomorrowPriorities = _tomorrowPrioritySnapshot.value;
    if (tomorrowPriorities.hasData && !tomorrowPriorities.hasError) {
      final tomorrow = _tomorrow;
      unawaited(
        publishCapacityPlan(
          capacityPlan(
            dayKey: localDayKey(tomorrow),
            start: tomorrow,
            wrapUp: tomorrow.add(Duration(minutes: _wrapUpMinutes)),
            items: _effortItems(tomorrow, [
              for (final e in _tomorrowEvents)
                if (!e.isAllDay) e,
            ], tomorrowPriorities.data!),
            untimedOpen: _untimedOpen(tomorrow, tomorrowPriorities.data!),
          ),
        ),
      );
    }
    final timed = [
      for (final e in _events)
        if (!e.isAllDay) e,
    ];
    final plan = _todayPlan(
      now,
      timed,
      priorities.data!,
      _capacitySnapshot.value.data?.score ??
          _briefSnapshot.value.data?.capacity.score,
    );
    final live = plan.live;
    if (live == null) return;
    unawaited(
      publishCapacityLeft(
        live,
        capacityLeftPath(
          day: plan.day,
          live: live,
          now: now,
          wrapUp: DateUtils.dateOnly(
            now,
          ).add(Duration(minutes: _wrapUpMinutes)),
        ),
        capacityBlocks(
          _effortItems(DateUtils.dateOnly(now), timed, priorities.data!),
        ),
      ),
    );
  }

  /// Efforts of the open priorities on [day] that have no time slot there.
  List<Object?> _untimedOpen(DateTime day, List<DailyPriority> priorities) => [
    for (final p in priorities)
      if (!p.completed &&
          (p.isAllDay ||
              p.sourceStart == null ||
              !DateUtils.isSameDay(p.sourceStart, day)))
        p.planning['effort'],
  ];

  void _connectPriorities() {
    final today = _priorityDay;
    final tomorrow = _tomorrow;
    _prioritySnapshot.connectFactory(() => DailyPriorityService.watch(today));
    _tomorrowPrioritySnapshot.connectFactory(
      () => DailyPriorityService.watch(tomorrow),
    );
    _habitSnapshot.connectFactory(
      () => DailyPriorityService.watch(today, habits: true),
    );
    _templateSnapshot.connectFactory(DailyPriorityService.watchTemplates);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    // Set first: showing publishes held-back updates, and _onCapacity reads
    // it.
    final changed = _screenActive != active;
    _screenActive = active;
    _briefSnapshot.setActive(active);
    _capacitySnapshot.setActive(active);
    _burnoutSnapshot.setActive(active);
    _trainingLoadSnapshot.setActive(active);
    _weeklyReviewSnapshot.setActive(active);
    _prioritySnapshot.setActive(active);
    _tomorrowPrioritySnapshot.setActive(active);
    _habitSnapshot.setActive(active);
    _templateSnapshot.setActive(active);
    if (!changed) return;
    _clockTimer?.cancel();
    if (!active) return;
    if (!_handleDayRollover()) {
      // Tags saved elsewhere (Home's check-in, Journal) since last shown.
      _loadEnergyFactors(_priorityDay);
      _loadEffortContext(_priorityDay);
      _refreshBriefClock();
      if (_eventsStale) unawaited(_loadTodayEvents());
    }
    _clockTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      if (!_handleDayRollover()) {
        _refreshBriefClock();
        setState(() {});
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && _screenActive) {
      if (!_handleDayRollover()) {
        _refreshBriefClock();
        // Pick up events added in the Calendar app while we were away. The
        // calendar cache (30 s) absorbs quick app switches.
        unawaited(_loadTodayEvents());
      }
    } else if (state == AppLifecycleState.resumed) {
      _eventsStale = true; // reloads when this tab is next shown
    }
  }

  bool _handleDayRollover() {
    final today = DateUtils.dateOnly(DateTime.now());
    if (DateUtils.isSameDay(today, _priorityDay)) return false;

    setState(() {
      _priorityDay = today;
      _connectBriefMetrics(today);
      _connectPriorities();
    });
    unawaited(_loadTodayEvents());
    return true;
  }

  Stream<MetricWindow>? _metricsStreamFor(DateTime day) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null;
    final period = DateFormat('yyyy-MM-dd').format(day);
    return MetricsRepository.instance.watch(
      uid: uid,
      endDay: period,
      projection: MetricsProjection.dailyBrief,
      startDay: DateFormat(
        'yyyy-MM-dd',
      ).format(DateTime(day.year, day.month, day.day - 28)),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    CalendarService.eventsChanged.removeListener(_onEventsChanged);
    _clockTimer?.cancel();
    _briefSnapshot.dispose();
    _capacitySnapshot.dispose();
    _burnoutSnapshot.dispose();
    _trainingLoadSnapshot.dispose();
    _weeklyReviewSnapshot.dispose();
    _prioritySnapshot.dispose();
    _tomorrowPrioritySnapshot.dispose();
    _habitSnapshot.dispose();
    _templateSnapshot.dispose();
    super.dispose();
  }

  /// [forceRefresh] bypasses the shared calendar cache. Used by pull-to-refresh
  /// and after the user edits an event, where reusing a cached range would
  /// show them what they just changed away from.
  /// Today's and tomorrow's events, in start order.
  (List<_CalendarEvent>, List<_CalendarEvent>) _splitDays(
    List<gcal.Event> calendarEvents,
    DateTime dayStart,
  ) {
    final dayEnd = dayStart.add(const Duration(days: 1));
    final tomorrowEnd = dayStart.add(const Duration(days: 2));
    final allEvents =
        calendarEvents
            .map(_CalendarEvent.fromGoogle)
            .whereType<_CalendarEvent>()
            .toList()
          ..sort((a, b) => a.start.compareTo(b.start));
    return (
      allEvents
          .where((e) => e.start.isBefore(dayEnd) && e.end.isAfter(dayStart))
          .toList(),
      allEvents
          .where((e) => e.start.isBefore(tomorrowEnd) && e.end.isAfter(dayEnd))
          .toList(),
    );
  }

  /// Fills the screen with the schedule saved last time, unless the live
  /// one got here first. Display only: nothing is rated, synced or saved
  /// from it.
  Future<void> _showSnapshot(
    String uid,
    int generation,
    DateTime dayStart,
    DateTime tomorrowEnd,
  ) async {
    final saved = await CalendarSnapshotService.eventsBetween(
      uid,
      dayStart,
      tomorrowEnd,
    );
    if (saved == null ||
        !mounted ||
        generation != _loadGeneration ||
        _calendarLoadedAt != null) {
      return;
    }
    final (events, tomorrowEvents) = _splitDays(saved.events, dayStart);
    setState(() {
      _events = events;
      _tomorrowEvents = tomorrowEvents;
      _eventsFromSnapshot = true;
      _snapshotSavedAt = saved.savedAt;
    });
  }

  Future<void> _loadTodayEvents({bool forceRefresh = false}) async {
    final generation = ++_loadGeneration;
    _eventsStale = false;
    if (mounted) setState(() => _isLoading = true);
    final now = DateTime.now();
    final dayStart = DateTime(now.year, now.month, now.day);
    final dayEnd = DateTime(now.year, now.month, now.day + 1);
    final tomorrowEnd = DateTime(now.year, now.month, now.day + 2);

    final connected = _anyCalendarConnected();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final snapshotShown =
        _calendarLoadedAt == null && !_eventsFromSnapshot && uid != null
        ? _showSnapshot(uid, generation, dayStart, tomorrowEnd)
        : null;
    final failuresBefore = CalendarService.fetchFailures;
    late List<dynamic> results;
    try {
      results = await Future.wait([
        CalendarService.getEventsBetween(
          dayStart,
          tomorrowEnd,
          forceRefresh: forceRefresh,
        ).timeout(const Duration(seconds: 8)),
      ]);
    } catch (error) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _isLoading = false;
          _calendarLoadError =
              'Could not refresh the schedule. Pull down to retry.';
        });
      }
      return;
    }

    final calendarEvents = results[0] as List<gcal.Event>;
    final calendarConnected = await connected;
    MeetingPatternsService.rememberNames(calendarEvents);
    final (events, tomorrowEvents) = _splitDays(calendarEvents, dayStart);

    if (!mounted || generation != _loadGeneration) return;
    // A calendar that couldn't be read comes back empty, like a free day.
    final fetchFailed = CalendarService.fetchFailures != failuresBefore;
    if (fetchFailed) {
      await snapshotShown;
      if (!mounted || generation != _loadGeneration) return;
      // Keep the plan on screen (saved or last loaded) rather than
      // emptying the day.
      if (_eventsFromSnapshot || _calendarLoadedAt != null) {
        setState(() {
          _isLoading = false;
          _calendarLoadError =
              'Could not refresh the schedule. Pull down to retry.';
        });
        return;
      }
    }
    if (uid != null && !fetchFailed) {
      unawaited(
        CalendarSnapshotService.save(
          uid,
          dayStart,
          tomorrowEnd,
          calendarEvents,
        ),
      );
    }
    // The schedule may have just changed (pull to refresh, an edit).
    if (forceRefresh) unawaited(DayRecordService.sync());
    setState(() {
      _calendarLoadedAt = DateTime.now();
      _eventsFromSnapshot = false;
      _calendarConnected = calendarConnected;
      _events = events;
      _tomorrowEvents = tomorrowEvents;
      unawaited(_rateEvents([...events, ...tomorrowEvents]));
      // Tonight's reminder moves earlier for an early start tomorrow.
      unawaited(
        WindDownReminders.sync(tomorrowFirstEvent: _tomorrowFirst()?.start),
      );
      _calendarLoadError = fetchFailed
          ? 'Could not refresh the schedule. Pull down to retry.'
          : null;
      _isLoading = false;
    });
    unawaited(_loadPatterns());
    try {
      await DailyPriorityService.materializeRecurring(dayStart);
      await DailyPriorityService.materializeRecurring(dayEnd);
    } catch (error) {
      debugPrint('Could not generate daily priorities: $error');
    }
  }

  /// Whether Google or Outlook is connected; true when the check fails, so
  /// the connect prompt never shows by mistake.
  static Future<bool> _anyCalendarConnected() async {
    try {
      return await CalendarService.hasCalendarAccess() ||
          (OutlookCalendarService.enabled &&
              await OutlookCalendarService.isSignedIn());
    } catch (_) {
      return true;
    }
  }

  /// Opens Settings, where Connections is, then reloads in case a calendar
  /// was connected there.
  Future<void> _openConnections() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()));
    if (mounted) await _loadTodayEvents(forceRefresh: true);
  }

  Future<void> _handleEventTap(_CalendarEvent event) async {
    if (!mounted) return;
    final action = await showCalendarEventSummarySheet(
      context,
      event: CalendarEventSummaryData(
        title: event.title,
        start: event.start,
        end: event.end,
        isAllDay: event.isAllDay,
        isRecurring: event.isRecurring,
        color: event.color,
        calendarName: CalendarService.isOutlook(event.event)
            ? 'Outlook'
            : 'Google Calendar',
        canEdit: true,
        typeEvent: event.isAllDay ? null : _cognitiveInput(event),
        seriesKey: seriesKeyFor(event.event.recurringEventId),
        reaction: _reactions[event.sourceEventKey],
      ),
    );
    if (!mounted) return;
    switch (action) {
      case CalendarEventSummaryAction.edit:
        await _editGoogleEvent(event.event);
        return;
      case CalendarEventSummaryAction.delete:
        await _deleteGoogleEvent(event.event);
        return;
      case null:
        return;
    }
  }

  Future<void> _editGoogleEvent(gcal.Event event) async {
    final result = await showEditCalendarEventSheet(context, event: event);
    if (result == null || !mounted) return;

    try {
      setState(() => _isLoading = true);
      final allEvents = result.scope == EventScope.allEvents;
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
          allEvents: allEvents,
        );
      }
      await _loadTodayEvents();
      _showMessage(
        result.action == CalendarEventEditAction.delete
            ? 'Event deleted.'
            : 'Event updated.',
      );
    } catch (error) {
      if (mounted) setState(() => _isLoading = false);
      debugPrint('Save calendar event failed: $error');
      _showMessage("Couldn't save the event. Try again.", error: true);
    }
  }

  Future<void> _deleteGoogleEvent(gcal.Event event) async {
    final scope = await confirmEventDelete(
      context,
      title: event.summary ?? 'Untitled event',
      repeating: event.recurringEventId != null,
    );
    if (scope == null || !mounted) return;

    try {
      setState(() => _isLoading = true);
      await CalendarService.deleteEvent(event, scope: scope);
      await _loadTodayEvents();
      _showMessage('Event deleted.');
    } catch (error) {
      if (mounted) setState(() => _isLoading = false);
      debugPrint('Delete calendar event failed: $error');
      _showMessage("Couldn't delete the event. Try again.", error: true);
    }
  }

  Future<void> _createGoogleEvent() async {
    final now = DateTime.now();
    final initialStart = DateTime(
      now.year,
      now.month,
      now.day,
      now.minute < 30 ? now.hour : now.hour + 1,
      now.minute < 30 ? 30 : 0,
    );
    final draft = await showAddCalendarEventSheet(
      context,
      initialStart: initialStart,
      initialEnd: initialStart.add(const Duration(hours: 1)),
    );
    if (draft == null || !mounted) return;
    await _saveGoogleEvent(draft);
  }

  Future<void> _saveGoogleEvent(CalendarEventDraft draft) async {
    try {
      setState(() => _isLoading = true);
      final message = await saveEventDraft(draft);
      await _loadTodayEvents();
      _showMessage(message);
    } catch (error) {
      if (mounted) setState(() => _isLoading = false);
      debugPrint('Create calendar event failed: $error');
      _showMessage("Couldn't add the event. Try again.", error: true);
    }
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;
    showToast(context, message, kind: error ? ToastKind.error : ToastKind.info);
  }

  @override
  Widget build(BuildContext context) {
    // Calendar, workouts, wrap-up time and the clock arrive by setState.
    _publishCapacityLeft();
    final colors = context.vivordoColors;
    final timedEvents = _events.where((event) => !event.isAllDay).toList();
    final watchItem = findNextBackToBackEventBlock(
      timedEvents.map(
        (event) => ScheduledEventWindow(
          title: event.title,
          start: event.start,
          end: event.end,
        ),
      ),
    );

    return Scaffold(
      backgroundColor: colors.page,
      body: CollapsingTitle(
        title: 'My Day',
        threshold: 48,
        child: SafeArea(
          // With the iPhone Duo's side rail nothing covers the bottom edge, so the
          // page runs under it like a native list instead of stopping short of it.
          bottom: !DuoPose.of(context).trailingTabBar,
          child: _buildPage(
            head: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'My Day',
                          // Large titles stop growing at 1.5x, as in iOS.
                          textScaler: MediaQuery.textScalerOf(
                            context,
                          ).clamp(maxScaleFactor: 1.5),
                          style: TextStyle(
                            fontSize: 34,
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          DateFormat('EEEE, MMMM d').format(DateTime.now()),
                          style: TextStyle(color: colors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    key: widget.actionsKey,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const InvitesButton(),
                      IconButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const JournalScreen(),
                          ),
                        ),
                        tooltip: 'Journal',
                        // Outlined like its neighbours; filled, it looked
                        // selected.
                        icon: const Icon(
                          CupertinoIcons.book,
                          color: MyDayScreen.purple,
                        ),
                      ),
                      IconButton(
                        onPressed: _openCalendar,
                        tooltip: 'Calendar',
                        icon: const Icon(
                          CupertinoIcons.calendar,
                          color: MyDayScreen.purple,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (_calendarLoadError != null) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      CupertinoIcons.cloud,
                      size: 16,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _calendarLoadError!,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
            brief: [
              const SizedBox(height: 18),
              KeyedSubtree(
                key: widget.briefKey,
                child: _buildDayOutlookCard(timedEvents: timedEvents),
              ),
            ],
            now: [
              // What's on now comes straight after the brief: it changes
              // hour to hour, the alerts below over days.
              const SizedBox(height: 24),
              KeyedSubtree(
                key: widget.nowKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _SectionLabel('Now'),
                    const SizedBox(height: 10),
                    _SectionCard(
                      child: ListenableBuilder(
                        listenable: _prioritySnapshot,
                        builder: (context, _) =>
                            _buildNowCard(timedEvents, watchItem),
                      ),
                    ),
                  ],
                ),
              ),
              _buildAlerts(),
              const SizedBox(height: 24),
              KeyedSubtree(
                key: widget.prioritiesKey,
                child: _buildPriorities(),
              ),
            ],
            timeline: [
              const SizedBox(height: 24),
              KeyedSubtree(
                key: widget.timelineKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: _SectionLabel("Today's timeline"),
                        ),
                        IconButton(
                          onPressed: _isLoading ? null : _createGoogleEvent,
                          tooltip: 'Add event',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(
                            CupertinoIcons.add,
                            color: MyDayScreen.purple,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    _buildTimeline(),
                    // Which of today's events usually raise or lower your
                    // heart rate, or how far it is from knowing.
                    MeetingPatternsRow(
                      patterns: _patterns,
                      now: DateTime.now(),
                      today: todaysPatternMeetings(
                        patterns: _patterns,
                        now: DateTime.now(),
                        events: patternEventsFrom(_events.map((e) => e.event)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            tomorrow: [
              const SizedBox(height: 24),
              ValueListenableBuilder<AsyncSnapshot<List<DailyPriority>>>(
                valueListenable: _tomorrowPrioritySnapshot,
                builder: (context, snapshot, _) => TomorrowPreview(
                  key: widget.tomorrowKey,
                  day: _tomorrow,
                  loading:
                      _isLoading ||
                      snapshot.connectionState == ConnectionState.waiting,
                  error:
                      _calendarLoadError ??
                      (snapshot.hasError
                          ? 'Could not load tomorrow’s priorities.'
                          : null),
                  events: _tomorrowEvents
                      .map(
                        (e) => TomorrowPreviewEvent(
                          title: e.title,
                          start: e.start,
                          end: e.end,
                          allDay: e.isAllDay,
                          onTap: () => _handleEventTap(e),
                        ),
                      )
                      .toList(),
                  priorities: snapshot.data ?? const [],
                  onEdit: _editPriority,
                  onToggle: _togglePriority,
                  onViewDay: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            MonthCalendarScreen(initialDay: _tomorrow),
                      ),
                    );
                    if (mounted) await _loadTodayEvents();
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One scrolling list on a phone. On an unfolded iPhone Duo the brief and
  /// the timeline keep the right pane, where the closed phone had them, and
  /// what is on now, the alerts, priorities and tomorrow take the left;
  /// each side scrolls on its own.
  /// Unfolded, the daily brief is a strip until it is tapped open.
  bool _briefOpen = false;

  Widget _buildPage({
    required List<Widget> head,
    required List<Widget> brief,
    required List<Widget> now,
    required List<Widget> timeline,
    required List<Widget> tomorrow,
  }) {
    Widget refreshing(Widget child) => RefreshIndicator(
      onRefresh: hapticRefresh(() => _loadTodayEvents(forceRefresh: true)),
      child: child,
    );
    if (!DuoPose.of(context).twoPane) {
      return refreshing(
        ListView(
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 140),
          children: [...head, ...brief, ...now, ...timeline, ...tomorrow],
        ),
      );
    }
    return DuoPanes(
      cover: refreshing(
        ListView(
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 140),
          children: [
            ...head,
            ...brief,
            if (_briefOpen)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => setState(() => _briefOpen = false),
                  style: TextButton.styleFrom(
                    foregroundColor: MyDayScreen.purple,
                  ),
                  child: const Text('Show less'),
                ),
              ),
            ...timeline,
          ],
        ),
      ),
      extra: ListView(
        padding: const EdgeInsets.fromLTRB(18, 22, 0, 140),
        // Each group opens with the gap from the section above it.
        children: [...now.skip(1), ...tomorrow],
      ),
    );
  }

  /// Tomorrow's first timed event, which sets tonight's bed-by.
  _CalendarEvent? _tomorrowFirst() => ([
    for (final e in _tomorrowEvents)
      if (!e.isAllDay) e,
  ]..sort((a, b) => a.start.compareTo(b.start))).firstOrNull;

  Future<void> _setWindDownReminder(bool on, DateTime? firstEvent) async {
    final before = _windDownReminder;
    setState(() => _windDownReminder = on);
    try {
      await WindDownReminders.setEnabled(on, tomorrowFirstEvent: firstEvent);
      if (!on) {
        _showMessage(
          'No wind-down reminder. You can turn it on any time in Settings '
          'or from the Sleep screen.',
        );
      }
    } catch (_) {
      if (mounted) setState(() => _windDownReminder = before);
      _showMessage("Couldn't update your reminder.", error: true);
    }
  }

  void _loadEnergyFactors(DateTime day) => unawaited(
    DailyTagsService.energyFactorsFor(day).then((factors) {
      if (mounted && !identical(factors, _energyFactors)) {
        setState(() => _energyFactors = factors);
      }
    }),
  );

  void _loadEffortContext(DateTime day) {
    unawaited(
      loadTodayEffortContext(day).then((context) {
        if (mounted) setState(() => _effortContext = context);
      }),
    );
    // The Capacity and Demand sheets then open with their chart drawn.
    unawaited(ScoreHistory.warm(ScoreHistoryKind.plannedVsActual));
  }

  /// Today's energy forecast (docs/scores.md §8), once any night is
  /// recorded or your usual sleep times are set. Tomorrow's first timed event
  /// sets tonight's bed-by.
  EnergyForecast? _energyForecast(DateTime today) {
    final nights = _briefSnapshot.value.data?.sleepNights ?? const [];
    if (nights.isEmpty && _sleepSchedule == null) return null;
    return forecastEnergy(
      day: today,
      nights: nights,
      sleepNeedHours: _sleepNeedHours,
      tomorrowFirstEvent: _tomorrowFirst()?.start,
      schedule: _sleepSchedule,
      factors: _energyFactors,
    );
  }

  /// Burnout and training-load alerts opened out to their full card:
  /// "day|alert|level". They start as one row each; a tap opens one out
  /// and its chevron folds it back. The next day, or a new level, it's a
  /// row again.
  final _alertsExpanded = <String>{};

  /// Burnout, training load and Sunday's review, most serious first
  /// ([rankMyDayAlerts]): a row each, opened out to its card by a tap.
  Widget _buildAlerts() => ListenableBuilder(
    listenable: Listenable.merge([
      _weeklyReviewSnapshot,
      _burnoutSnapshot,
      _trainingLoadSnapshot,
    ]),
    builder: (context, _) {
      final burnout = _burnoutSnapshot.value.data;
      final load = _trainingLoadSnapshot.value.data;
      final review = _weeklyReviewSnapshot.value.data;
      final alerts = rankMyDayAlerts(
        burnout: burnout?.level,
        trainingLoad: load?.state,
        weeklyReview: review != null,
      );
      if (alerts.isEmpty) return const SizedBox.shrink();
      final today = localDayKey(DateTime.now());
      final burnoutKey = '$today|burnout|${burnout?.level}';
      final loadKey = '$today|load|${load?.state}';
      Widget card(MyDayAlert alert) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: switch (alert) {
          MyDayAlert.burnout => BurnoutCard(
            view: burnout!,
            compact: !_alertsExpanded.contains(burnoutKey),
            onExpand: () => setState(() => _alertsExpanded.add(burnoutKey)),
            onCollapse: () =>
                setState(() => _alertsExpanded.remove(burnoutKey)),
          ),
          MyDayAlert.trainingLoad => TrainingLoadAlert(
            view: load!,
            compact: !_alertsExpanded.contains(loadKey),
            onExpand: () => setState(() => _alertsExpanded.add(loadKey)),
            onCollapse: () => setState(() => _alertsExpanded.remove(loadKey)),
          ),
          MyDayAlert.weeklyReview => WeeklyReviewCard(state: review!),
        },
      );
      // A row opening out to its card moves the plan below over a moment
      // instead of in one frame.
      return AnimatedSize(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 250),
        curve: Curves.easeInOut,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 12),
            for (final alert in alerts) card(alert),
          ],
        ),
      );
    },
  );

  /// Tonight in the evening brief: wind-down and bed-by (tap for the
  /// forecast), and the wind-down reminder switch.
  Widget _briefTonight(EnergyForecast tonight) {
    final windDown = tonight.window(EnergyPhase.windDown);
    final first = _tomorrowFirst();
    final text = [
      if (windDown != null)
        'Wind down ${DateFormat.jm().format(windDown.start)}',
      'Bed by ${DateFormat.jm().format(tonight.bedBy)}',
    ].join(' · ');
    return Material(
      color: Colors.white.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showEnergyForecastSheet(context, tonight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(
            children: [
              const Icon(CupertinoIcons.moon, size: 18, color: Colors.white),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (windDown != null) ...[
                const Text(
                  'Remind me',
                  style: TextStyle(color: Color(0xFFE8E0FF), fontSize: 12),
                ),
                Switch.adaptive(
                  value: _windDownReminder == true,
                  activeTrackColor: const Color(0xFFD0A5FF),
                  onChanged: (on) => _setWindDownReminder(on, first?.start),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDayOutlookCard({
    required List<_CalendarEvent> timedEvents,
  }) => ValueListenableBuilder<AsyncSnapshot<DailyBriefMetricsSummary>>(
    valueListenable: _briefSnapshot,
    builder: (context, snapshot, _) {
      final summary = snapshot.data;
      final sleep = summary?.sleep;
      final capacity = summary?.capacity;
      final capacityNote = summary?.capacityNote ?? 'Still learning your usual';
      final stale = summary?.stale ?? true;
      final stressTime = summary?.stressTime;
      final healthTime = summary?.healthTime;
      final now = DateTime.now();
      final calendarReady = !_isLoading && _calendarLoadError == null;
      return ValueListenableBuilder<AsyncSnapshot<ServerCapacity?>>(
        valueListenable: _capacitySnapshot,
        builder: (context, serverSnapshot, _) => ListenableBuilder(
          // Tomorrow's too: the evening brief and card are about it.
          listenable: Listenable.merge([
            _prioritySnapshot,
            _tomorrowPrioritySnapshot,
            // The headline defers to the alerts shown under the brief.
            _burnoutSnapshot,
            _trainingLoadSnapshot,
          ]),
          builder: (context, _) {
            final priorities = _prioritySnapshot.value;
            // ponytail: falls back to the old on-device Capacity until
            // computeDailyCapacity is deployed and backfilled; remove the
            // fallback (and calculateDailyCapacity) after the rollout.
            final server = serverSnapshot.data;
            final capacityScore = server?.score ?? capacity?.score;
            final beforeSleep =
                capacityScore == null &&
                beforeTonightsSleep(
                  now,
                  sleepRecorded: sleep != null,
                  schedule: _sleepSchedule,
                );
            final capacityEmpty = capacityScore != null
                ? null
                : capacityEmptyState(
                    beforeSleep: beforeSleep,
                    sleepRecorded: sleep != null,
                    tracksSleep: (summary?.priorNights ?? 0) > 0,
                  );
            final capacityStale = server != null ? server.provisional : stale;
            final briefEvents = timedEvents
                .map(
                  (e) => BriefCommitment(
                    e.sourceEventKey,
                    e.title,
                    e.start,
                    e.end,
                  ),
                )
                .toList();
            final briefPriorities = (priorities.data ?? [])
                .map(
                  (p) => BriefPriority(
                    id: p.id,
                    completed: p.completed,
                    start: p.isAllDay ? null : p.sourceStart,
                    plannedDay: DateTime.tryParse(
                      p.planning['plannedDay'] as String? ?? '',
                    ),
                    minutes: (p.planning['minutes'] as num?)?.toInt(),
                    effort: p.planning['effort'] as String?,
                    eventKey: _linkedKey(p),
                  ),
                )
                .toList();
            final prioritiesReady = priorities.hasData && !priorities.hasError;
            // Live calendar: what gets saved, published or logged.
            final ready = calendarReady && prioritiesReady;
            // Also the saved schedule while the live one loads, and
            // today's while a refresh runs: what's shown.
            final refreshing =
                _isLoading &&
                _calendarLoadedAt != null &&
                DateUtils.isSameDay(_calendarLoadedAt, now);
            final shown =
                (calendarReady || _eventsFromSnapshot || refreshing) &&
                prioritiesReady;
            // Not loading any more, just failed: pull to refresh retries.
            final planFailed =
                !ready && (_calendarLoadError != null || priorities.hasError);
            // Demand: Effort still ahead today (docs/scores.md §2). In
            // the evening, once nothing is left, tomorrow's expected
            // Demand instead.
            final today = DateUtils.dateOnly(now);
            final tomorrow = today.add(const Duration(days: 1));
            final todayPriorities = priorities.data ?? const [];
            final plan = _todayPlan(
              now,
              timedEvents,
              todayPriorities,
              capacityScore,
            );
            final todayDemand = plan.day;
            // The day's whole plan, saved once for the Demand sheet's
            // planned-vs-actual history.
            if (ready && !PlannedDemandService.savedThisSession(today)) {
              final planned = plannedDemand(
                day: today,
                wrapUp: today.add(Duration(minutes: _wrapUpMinutes)),
                items: _effortItems(today, timedEvents, todayPriorities),
                untimed: [
                  for (final p in todayPriorities)
                    if (p.isAllDay ||
                        p.sourceStart == null ||
                        !DateUtils.isSameDay(p.sourceStart, today))
                      p.planning['effort'],
                ],
              );
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => PlannedDemandService.saveOnce(today, planned),
              );
            }
            final evening = plan.evening;
            final tomorrowPriorities =
                _tomorrowPrioritySnapshot.value.data ?? const [];
            final demand = evening
                ? buildDayEffort(
                    now: tomorrow,
                    from: tomorrow,
                    until: tomorrow.add(const Duration(days: 1)),
                    wrapUp: tomorrow.add(Duration(minutes: _wrapUpMinutes)),
                    items: _effortItems(tomorrow, [
                      for (final e in _tomorrowEvents)
                        if (!e.isAllDay) e,
                    ], tomorrowPriorities),
                    untimedOpen: _untimedOpen(tomorrow, tomorrowPriorities),
                  ).demand
                : todayDemand.demand;
            // Tomorrow is compared with your usual Capacity: tonight's
            // sleep isn't in yet, so today's says little about it.
            final usualCapacity = server?.usual?.round();
            final tomorrowCapacity = usualCapacity ?? capacityScore;
            final tomorrowHeavy =
                evening &&
                shown &&
                tomorrowCapacity != null &&
                demandFit(demand, tomorrowCapacity) == DemandFit.over;
            // A big day in the last 3 is lowering Capacity (docs/scores.md
            // §4): say why, unless the body has already bounced back.
            final bigDay = server?.bigDay;
            final recovering = bigDay != null && !bigDay.halved;
            // HRV and resting HR both far off their normal (docs/scores.md
            // §4): says what was measured, never why.
            final strained = server?.bodyStrain == true;
            final live = shown ? plan.live : null;
            // Demand against what's left (docs/scores.md §2).
            final headline = evening
                ? tomorrowHeavy
                      ? 'Tomorrow looks heavy'
                      : 'Today’s plan is done'
                : strained
                ? 'Your body’s under strain. Go easy today.'
                : recovering
                ? bigDayHeadline(bigDay, today)
                : capacityScore == null || !shown
                ? 'Make space for your day'
                : switch (live?.fit ?? demandFit(demand, capacityScore)) {
                    DemandFit.roomToSpare => roomToSpareHeadline(
                      burnout: _burnoutSnapshot.value.data?.level,
                      trainingLoad: _trainingLoadSnapshot.value.data?.state,
                    ),
                    DemandFit.over =>
                      live == null
                          ? 'More than you’ve got: protect a break'
                          : 'More than you’ve got left',
                    DemandFit.full => 'A full day ahead',
                  };
            final calendarText = shown
                ? remainingToday(
                    timedEvents.where((e) => e.end.isAfter(now)).length,
                    briefPriorities.where((p) => !p.completed).length,
                  )
                : 'Your plan isn’t fully loaded yet.';
            // Ways to lighten today (docs/scores.md §2), when Demand
            // outruns Capacity and the card isn't hidden for today.
            // In the evening, the same card for tomorrow's plan.
            final tomorrowEvents = [
              for (final e in _tomorrowEvents)
                if (!e.isAllDay) e,
            ];
            // A refresh keeps them: today's live schedule is still there.
            final fixable = ready || refreshing;
            final fixes = evening
                ? !fixable ||
                          !tomorrowHeavy ||
                          _eveningFixesHiddenDay == localDayKey(today)
                      ? const <DayFix>[]
                      : _dayFixes(
                          now,
                          tomorrowEvents,
                          tomorrowPriorities,
                          day: tomorrow,
                        )
                : !fixable ||
                      capacityScore == null ||
                      (live?.fit ?? demandFit(demand, capacityScore)) !=
                          DemandFit.over ||
                      _fixesHiddenDay == localDayKey(today)
                ? const <DayFix>[]
                : _dayFixes(now, timedEvents, todayPriorities);
            if (fixes.isNotEmpty) {
              _logFixesShown(fixes, day: evening ? tomorrow : today);
            }
            // Past the end-of-day time: tonight's wind-down and bed-by,
            // from the energy forecast.
            final tonight =
                now.isBefore(today.add(Duration(minutes: _wrapUpMinutes)))
                ? null
                : _energyForecast(today);
            // The evening notes the energy card used to carry.
            final bigDayRatio = server?.todayBigDayRatio;
            final lieIn = tonight == null
                ? null
                : weekendLieIn(summary?.sleepNights ?? const [], today);
            final tonightNote = tonight == null
                ? ''
                : [
                    if (bigDayRatio != null)
                      ' Big day today, about ${bigDayRatio.round()}× your '
                          'usual activity: keep tomorrow light.',
                    if (lieIn != null)
                      ' You slept in this weekend; your usual bedtime makes '
                          'tomorrow morning easier.',
                  ].join();
            final action = fixes.isEmpty && tonight == null
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (tonight != null) _briefTonight(tonight),
                      if (tonight != null && fixes.isNotEmpty)
                        const SizedBox(height: 8),
                      if (fixes.isNotEmpty)
                        BriefFix(
                          fixes: fixes,
                          tomorrow: evening,
                          showNumbers: context
                              .watch<ThemeController>()
                              .showScoreNumbers,
                          onOpen: (fix) => _openDayFix(
                            fix,
                            demand,
                            evening ? tomorrowEvents : timedEvents,
                            evening ? tomorrowPriorities : todayPriorities,
                            day: evening ? tomorrow : today,
                          ),
                          onHide: evening ? _hideEveningFixes : _hideDayFixes,
                        ),
                    ],
                  );
            String timeLabel(DateTime? t) =>
                t == null ? 'Not yet' : DateFormat('MMM d, h:mm a').format(t);
            if (ready) {
              latestDemand = (
                demand: demand,
                tomorrow: evening,
                headline: headline,
                capacity: capacityScore,
                at: now,
              );
              unawaited(
                publishSiriDemand(
                  demand: demand,
                  headline: headline,
                  tomorrow: evening,
                ),
              );
            }
            final brief =
                Selector<ThemeController, bool>(
                  selector: (_, c) => c.showScoreNumbers,
                  builder: (context, showNumbers, _) {
                    // Words view: the states the brief and its breakdowns
                    // show instead of numbers.
                    final energyWords = showNumbers
                        ? null
                        : live != null
                        ? capacityLeftWords(live, easy: _goEasy)
                        : briefEnergyState(
                            capacity: capacityScore,
                            usual: usualCapacity,
                            recovering: recovering,
                            emptyWord: capacityEmpty?.word,
                          );
                    final loadWords = showNumbers
                        ? null
                        : briefLoadState(
                            demand: shown ? demand : null,
                            capacity: evening
                                ? tomorrowCapacity
                                : live?.left.round() ?? capacityScore,
                            planFailed: planFailed,
                          );
                    return DailyBriefCard(
                      headline: headline,
                      compact: DuoPose.of(context).twoPane && !_briefOpen,
                      onOpen: () => setState(() => _briefOpen = true),
                      action: action,
                      // Last night against the need Home and Capacity use;
                      // nothing about sleep for someone who doesn't track it.
                      summary:
                          '${beforeSleep ? '' : sleepComparison(sleep, need: _sleepNeedHours, tracksSleep: sleep != null || (summary?.priorNights ?? 0) > 0, inBed: summary?.sleepInBed ?? false)} $calendarText$tonightNote'
                              .trim(),
                      // In the evening it sits beside tomorrow's Demand, so
                      // it shows what tomorrow is compared with.
                      capacityScore: evening && usualCapacity != null
                          ? usualCapacity
                          : capacityScore,
                      capacityLabel: evening && usualCapacity != null
                          ? 'Your usual'
                          : recovering
                          ? 'Recovering'
                          : server != null
                          ? server.note
                          : capacityEmpty?.label ?? capacityNote,
                      capacityEmptyIcon: capacityEmpty?.icon,
                      capacityLeft: live,
                      // The day's first look at a Capacity that has last
                      // night's sleep in it.
                      reveal:
                          _revealLoaded &&
                              _screenActive &&
                              _revealedDay != localDayKey(today) &&
                              live != null &&
                              server != null &&
                              !server.provisional
                          ? (
                              inputs: server.inputs,
                              aboveUsual: server.usual == null
                                  ? null
                                  : (server.score - server.usual!).round(),
                              onDone: () => _revealDone(localDayKey(today)),
                            )
                          : null,
                      evening:
                          evening &&
                              shown &&
                              plan.ended != null &&
                              tomorrowCapacity != null
                          ? (
                              today: plan.ended!,
                              tomorrowDemand: demand,
                              tomorrowCapacity: tomorrowCapacity,
                            )
                          : null,
                      onCapacityTap: live != null
                          ? () => _showCapacityToday(
                              live,
                              server,
                              now,
                              timedEvents,
                              todayPriorities,
                              energyWords,
                            )
                          : server != null
                          ? () => _showCapacityBreakdown(server, energyWords)
                          // No server Capacity yet (the phone's estimate, or
                          // none before sleep): no breakdown, but past days'
                          // history is still worth seeing.
                          : () => _showCapacityEstimate(
                              capacityScore,
                              capacityEmpty?.word,
                              capacityEmpty?.footer,
                            ),
                      onScheduleTap: !shown
                          ? null
                          : () => _showDemandBreakdown(
                              now: now,
                              evening: evening,
                              todayEvents: timedEvents,
                              todayPriorities: todayPriorities,
                              tomorrowPriorities: tomorrowPriorities,
                              capacity: evening
                                  ? tomorrowCapacity
                                  : live?.left.round() ?? capacityScore,
                              words: loadWords,
                            ),
                      scheduleScore: shown
                          ? demand.round().clamp(0, 100)
                          : null,
                      scheduleLabel: !shown
                          ? planFailed
                                ? "Didn't load · pull to retry"
                                : 'Loading your plan'
                          : evening
                          ? 'Expected tomorrow'
                          : 'Remaining today',
                      // What's missing, by name; tapping it opens the data
                      // sheet.
                      scheduleEmptyIcon: shown
                          ? null
                          : planFailed
                          ? CupertinoIcons.cloud
                          : CupertinoIcons.hourglass,
                      // A failed load still says so over the saved plan.
                      footer: planFailed
                          ? _eventsFromSnapshot && _snapshotSavedAt != null
                                ? "Couldn't refresh · plan from ${formatClock(_snapshotSavedAt!)}"
                                : "Your plan didn't load"
                          : !shown
                          ? 'Your plan is still loading'
                          : capacityEmpty?.footer ??
                                (!capacityStale
                                    ? 'Available data'
                                    : server != null
                                    ? "Waiting for last night's sleep"
                                    : "Health data hasn't synced recently"),
                      words: energyWords == null || loadWords == null
                          ? null
                          : (
                              energy: energyWords,
                              loadTitle: evening
                                  ? "Tomorrow's load"
                                  : "Today's load",
                              load: loadWords,
                            ),
                      onDetails: () => showInfoSheet(
                        context,
                        icon: CupertinoIcons.info_circle,
                        title: 'Daily Brief data',
                        summary:
                            'Where today\'s numbers come from. These are wellness estimates, not clinical assessments.',
                        items: [
                          AppleInfoItem(
                            'Calendar loaded',
                            _calendarLoadedAt == null
                                ? _eventsFromSnapshot &&
                                          _snapshotSavedAt != null
                                      ? 'Showing the plan saved at ${formatClock(_snapshotSavedAt!)} until it refreshes.'
                                      : 'Not yet.'
                                : '${timeLabel(_calendarLoadedAt)} (may use a short-lived cache).',
                            icon: CupertinoIcons.calendar,
                          ),
                          AppleInfoItem(
                            'Heart rate measured',
                            '${timeLabel(healthTime)}.',
                            icon: CupertinoIcons.heart,
                          ),
                          AppleInfoItem(
                            'Stress calculated',
                            '${timeLabel(stressTime)}.',
                            icon: CupertinoIcons.waveform_path,
                          ),
                          if (summary?.isFromCache == true)
                            const AppleInfoItem(
                              'Health data',
                              'From the local cache.',
                              icon: CupertinoIcons.tray,
                            ),
                          AppleInfoItem(
                            'Sleep baseline',
                            '${summary?.priorNights ?? 0} prior nights in the last 28 days; at least 7 required.',
                            icon: CupertinoIcons.moon,
                          ),
                          AppleInfoItem(
                            'Capacity',
                            server != null
                                ? 'This morning\'s Capacity is the day\'s budget; during the day the ring counts down by the Effort so far, and what\'s booked is the Demand still ahead. It compares last night\'s sleep with what you usually need, overnight HRV and resting heart rate with your normal, and how heavy yesterday was. A day of at least twice your usual activity lowers it for the next 3 days, less if your body has already recovered. It\'s compared with your usual after 7 days.${server.bodyNote == null ? '' : ' ${server.bodyNote}'}'
                                : 'Uses sleep and stress, not raw heart rate. Comparisons need 7 days with matching inputs and stress readings at a similar time of day.',
                            icon: CupertinoIcons.battery_75_percent,
                          ),
                          const AppleInfoItem(
                            'Demand',
                            'The Effort still ahead today: upcoming events (rated by how demanding they look), open priorities, and workouts planned in your calendar, with back-to-backs and anything after your end-of-day time weighing more. It\'s compared with Capacity: within 15 is a full day. In the evening it shows tomorrow\'s expected Demand. Timeline openings are gaps of 30 minutes or more. Untimed work doesn\'t block a specific opening.',
                            icon: CupertinoIcons.chart_bar,
                          ),
                        ],
                        buttonLabel: 'Close',
                      ),
                    );
                  },
                ).withScreenInsight(
                  ScreenInsight(
                    'my_day',
                    'Your day',
                    myDayPlanningInsight(
                      now: now,
                      events: briefEvents,
                      priorities: briefPriorities,
                      calendarReady: calendarReady,
                      prioritiesReady:
                          priorities.hasData && !priorities.hasError,
                      allDayEvents: _events
                          .where((e) => e.isAllDay && e.end.isAfter(now))
                          .length,
                    ),
                  ),
                );
            return brief;
          },
        ),
      );
    },
  );

  /// Why today's Capacity is what it is: each part against your usual.
  /// [words]: words view's Energy state, shown instead of numbers.
  void _showCapacityEstimate(int? score, String? emptyWord, String? why) =>
      showScoreBreakdown(
        context,
        kicker: 'Capacity today',
        score: score ?? 0,
        // Nothing to score yet: the empty state's word stands in.
        words: score == null
            ? (word: emptyWord ?? 'Not yet', tone: BriefTone.usual)
            : null,
        summary: score == null
            ? why ?? 'Not worked out yet'
            : 'Estimated on this phone',
        sections: const [],
        empty:
            'Today\'s breakdown appears once last night\'s sleep syncs and '
            'Vivordo works out your Capacity.',
        footer: 'History shows the Capacity saved for earlier days.',
        history: const ScoreHistory(kind: ScoreHistoryKind.capacity),
      );

  void _showCapacityBreakdown(ServerCapacity server, [BriefState? words]) {
    final usual = server.usual?.round();
    final diff = usual == null ? 0 : server.score - usual;
    showScoreBreakdown(
      context,
      kicker: 'Capacity today',
      score: server.score,
      words: words,
      history: ScoreHistory(
        kind: ScoreHistoryKind.capacity,
        usual: server.usual,
      ),
      summary: usual == null
          ? 'Still learning your usual'
          : words != null
          ? switch (diff) {
              <= -8 => 'Well below your usual',
              <= -3 => 'A bit below your usual',
              >= 8 => 'Well above your usual',
              >= 3 => 'A bit above your usual',
              _ => 'About your usual',
            }
          : diff == 0
          ? 'About your usual of $usual'
          : '${diff.abs()} ${diff < 0 ? 'below' : 'above'} your usual of $usual',
      sections: [(heading: null, rows: server.breakdown)],
      signed: true,
      footer: words != null
          ? 'Each line is whether that part helped or held back today\'s '
                'Capacity compared with a usual day for you. Sleep counts '
                'most, then your overnight body, your recent load and the '
                'morning check-in.'
          : 'Each line is how much that part moved today\'s Capacity compared '
                'with a usual day for you. Sleep counts most (45%), then your '
                'overnight body (35%), your recent load (20%) and the morning '
                'check-in (15%).',
    );
  }

  /// Today's Capacity as it stands: how much is left of this morning's, what
  /// went where, what's booked, and Demand against Effort over the last few
  /// days. Why this morning's number is what it is opens from here.
  void _showCapacityToday(
    CapacityLeft live,
    ServerCapacity? server,
    DateTime now,
    List<_CalendarEvent> events,
    List<DailyPriority> priorities,
    BriefState? words,
  ) {
    final today = DateUtils.dateOnly(now);
    final until = today.add(const Duration(days: 1));
    final wrapUp = today.add(Duration(minutes: _wrapUpMinutes));
    final items = _effortItems(today, events, priorities);
    final physical = _effortSoFar(now, events, priorities).physical;
    final spent = effortBreakdown(
      now: now,
      from: today,
      until: until,
      wrapUp: wrapUp,
      items: items,
      untimedDone: _untimedDone(today, priorities),
      physical: physical,
    );
    final ahead = demandBreakdown(
      now: now,
      from: today,
      until: until,
      wrapUp: wrapUp,
      items: items,
      untimedOpen: _untimedOpen(today, priorities),
    );
    final left = live.left < 0 ? 0 : live.left.round();
    final tonight = live.byTonight.round();
    showScoreBreakdown(
      context,
      kicker: 'Capacity today',
      score: left,
      words: words,
      summary: words != null
          ? 'Of the Capacity you started today with, against the plan still ahead'
          : '$left left · started today at ${live.morning} · '
                '${tonight < 0 ? 'short by ${-tonight} tonight' : '$tonight by tonight'}',
      history: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (server != null)
            TextButton(
              onPressed: () => _showCapacityBreakdown(server, words),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: VivordoTheme.brand,
              ),
              child: Text(
                words != null
                    ? 'Why you started today where you did ›'
                    : 'Why you started at ${live.morning} ›',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          const ScoreHistory(kind: ScoreHistoryKind.plannedVsActual),
        ],
      ),
      empty: 'Nothing has taken effort or is booked yet today.',
      sections: [
        (
          heading: words != null
              ? 'Where it went'
              : 'Where it went · ${spent.total.round()}',
          rows: [
            ...spent.mental,
            if (physical > 0)
              BreakdownRow(
                'Workouts and exercise',
                'Extra calories count when there\'s no exercise',
                points: physical,
              ),
          ],
        ),
        (
          heading: words != null
              ? 'Booked for later'
              : 'Booked for later · ${ahead.total.round()}',
          rows: ahead.rows,
        ),
      ],
      footer:
          'This morning\'s Capacity is the day\'s budget: the Effort so far '
          'comes off it, and what\'s booked is the Demand still ahead. In '
          'the chart each day has two bars. Grey is the Demand that was '
          'planned for that day. Next to it is the Effort the day actually '
          'took: purple when it stayed near the plan, orange when it ran '
          'more than a quarter over.',
    );
  }

  /// Why Demand is what it is: each event and priority still ahead with its
  /// points, and today's events that don't count, with why.
  void _showDemandBreakdown({
    required DateTime now,
    required bool evening,
    required List<_CalendarEvent> todayEvents,
    required List<DailyPriority> todayPriorities,
    required List<DailyPriority> tomorrowPriorities,
    required int? capacity,
    BriefState? words,
  }) {
    final today = DateUtils.dateOnly(now);
    final day = evening ? today.add(const Duration(days: 1)) : today;
    final result = demandBreakdown(
      now: evening ? day : now,
      from: day,
      until: day.add(const Duration(days: 1)),
      wrapUp: day.add(Duration(minutes: _wrapUpMinutes)),
      items: evening
          ? _effortItems(day, [
              for (final e in _tomorrowEvents)
                if (!e.isAllDay) e,
            ], tomorrowPriorities)
          : _effortItems(today, todayEvents, todayPriorities),
      untimedOpen: _untimedOpen(
        day,
        evening ? tomorrowPriorities : todayPriorities,
      ),
    );
    final leftOut = [
      for (final e in evening ? _tomorrowEvents : _events)
        if (e.end.isAfter(now))
          if (e.isAllDay ? null : _cognitiveInput(e) case final input
              when input == null || !input.contributesToSchedule)
            BreakdownRow(
              e.title.isEmpty ? 'Untitled' : e.title,
              input == null
                  ? 'All-day event'
                  : input.isDeclined
                  ? 'You declined it'
                  : input.showsAsFree
                  ? 'Marked Free in your calendar · tap to count it'
                  : 'Not counted',
              leftOut: true,
              item: input == null
                  ? null
                  : (
                      event: input,
                      score: CalendarCognitiveLoadService.scoreLocally(input),
                      done: false,
                      open: false,
                    ),
            ),
    ];
    final fit = capacity == null
        ? null
        : switch (demandFit(result.total, capacity)) {
            DemandFit.roomToSpare =>
              _goEasy ? 'room, but go easy' : 'room to spare',
            DemandFit.full => 'a full day',
            DemandFit.over => 'more than you\'ve got',
          };
    showScoreBreakdown(
      context,
      kicker: evening ? 'Tomorrow\'s demand' : 'Demand still ahead',
      history: const ScoreHistory(kind: ScoreHistoryKind.plannedVsActual),
      empty: evening
          ? 'Nothing planned for tomorrow yet.'
          : 'Nothing left on your plan today.',
      score: result.total.round(),
      words: words,
      summary: fit == null
          ? 'Capacity isn\'t in yet'
          : words != null
          ? 'Against ${evening ? 'your usual' : 'your'} Capacity · $fit'
          : 'Against ${evening ? 'your usual' : 'your'} Capacity of $capacity · $fit',
      sections: [
        (heading: null, rows: result.rows),
        if (leftOut.isNotEmpty) (heading: 'Not counted', rows: leftOut),
      ],
      footer:
          'Each day has two bars. Grey is the Demand that was planned for '
          'that day. Next to it is the Effort the day actually took: purple '
          'when it stayed near the plan, orange when it ran more than a '
          'quarter over.',
    );
  }

  /// Today's Demand as [buildDayEffort] prices it, for trying fixes.
  double _demandToday(
    DateTime now,
    List<EffortItem> items,
    List<Object?> untimed,
  ) {
    final today = DateUtils.dateOnly(now);
    return buildDayEffort(
      now: now,
      from: today,
      until: today.add(const Duration(days: 1)),
      wrapUp: today.add(Duration(minutes: _wrapUpMinutes)),
      items: items,
      untimedOpen: untimed,
    ).demand;
  }

  /// A one-off priority of your own: recurring and calendar ones stay put.
  bool _priorityMovable(DailyPriority p) =>
      !p.completed &&
      p.source == 'manual' &&
      p.templateId == null &&
      _linkedKey(p) == null;

  /// Fixes for today, or with [day] (tomorrow, in the evening) for that
  /// day's whole plan.
  List<DayFix> _dayFixes(
    DateTime now,
    List<_CalendarEvent> events,
    List<DailyPriority> priorities, {
    DateTime? day,
  }) {
    final today = DateUtils.dateOnly(now);
    final planDay = day ?? today;
    // Tomorrow's items are all still ahead.
    final from = day ?? now;
    final items = _effortItems(planDay, events, priorities);
    final byKey = {for (final e in events) e.sourceEventKey: e};
    final byPath = {
      for (final p in priorities) 'priority:${p.reference.path}': p,
    };
    bool canMove(EffortItem item) {
      if (byPath[item.event.id] case final p?) return _priorityMovable(p);
      final event = byKey[item.event.id];
      return event != null && !event.isPriorityLinked && !event.isAllDay;
    }

    final tonight = _energyForecast(today);
    final energy = day == null || tonight == null
        ? tonight
        : tomorrowEnergyForecast(
            tonight: tonight,
            today: today,
            nights: _briefSnapshot.value.data?.sleepNights ?? const [],
            schedule: _sleepSchedule,
          );
    // A break goes in the calendar, so it needs a connected one.
    final calendar = events.isNotEmpty;
    final found = findDayFixes(
      now: from,
      items: items,
      // Every kind, so learning chooses the three to show.
      max: DayFixKind.values.length,
      untimed: [
        for (final p in priorities)
          if (_priorityMovable(p) &&
              (p.isAllDay ||
                  p.sourceStart == null ||
                  !DateUtils.isSameDay(p.sourceStart, planDay)))
            (
              id: p.reference.path,
              title: p.title,
              effort: p.planning['effort'],
            ),
      ],
      demandOf: (items, untimed) => _demandToday(from, items, untimed),
      canMove: canMove,
      fits: energy == null
          ? const []
          : fitDayToEnergy(forecast: energy, items: items, now: from),
    ).where((f) => calendar || f.kind != DayFixKind.addBreak).toList();
    return rankByHistory(found, _fixHistory, today);
  }

  /// day_fixes for [day] (default today). Fixes offered the evening before
  /// are filed under the day they're for, marked `evening`.
  DocumentReference<Map<String, dynamic>>? _fixDay([DateTime? day]) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null
        ? null
        : FirebaseFirestore.instance
              .collection('users')
              .doc(uid)
              .collection('day_fixes')
              .doc(localDayKey(day ?? DateTime.now()));
  }

  bool _isTomorrow(DateTime? day) =>
      day != null && day.isAfter(DateUtils.dateOnly(DateTime.now()));

  /// Merges [fields] into [day]'s entry for [kind]: what happened to it, and
  /// for later learning the kind of item (never its title).
  Future<void> _logFix(
    DayFixKind kind,
    Map<String, Object?> fields, {
    DateTime? day,
  }) async {
    try {
      await _fixDay(day)?.set({
        'kinds': {
          kind.name: {...fields, if (_isTomorrow(day)) 'evening': true},
        },
      }, SetOptions(merge: true));
    } catch (_) {
      // Learning misses one entry; nothing the person sees changes.
    }
  }

  void _logFixesShown(List<DayFix> fixes, {required DateTime day}) {
    final key = localDayKey(day);
    for (final fix in fixes) {
      if (!_fixesShown.add('$key:${fix.kind.name}')) continue;
      unawaited(
        _logFix(fix.kind, {
          'shown': true,
          'item': {'category': fix.category, 'guests': fix.guests},
        }, day: day),
      );
    }
  }

  /// A fix applied (or, with [undone], taken back), on the day it's for.
  Future<void> _logFixUsed(DayFixKind kind, {bool undone = false}) => _logFix(
    kind,
    {'shown': true, 'used': true, 'undone': undone},
    day: _openFixDay,
  );

  Future<void> _hideDayFixes() async {
    final day = localDayKey(DateTime.now());
    setState(() => _fixesHiddenDay = day);
    Future<void> save(bool hidden) async {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      try {
        await FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .collection('day_fixes')
            .doc(day)
            .set({'hidden': hidden}, SetOptions(merge: true));
      } catch (_) {
        // Still hidden (or shown) for this session.
      }
    }

    unawaited(save(true));
    if (await _showUndo('Hidden until tomorrow')) {
      if (mounted) setState(() => _fixesHiddenDay = null);
      await save(false);
    }
  }

  /// Swiped away: "Plan my day" hidden for today, for these [untimed]
  /// priorities, with Undo.
  Future<void> _hidePlanMyDay(List<DailyPriority> untimed) async {
    final day = localDayKey(DateTime.now());
    final ids = {for (final p in untimed) p.reference.path};
    setState(() {
      _planHiddenDay = day;
      _planHiddenIds = ids;
    });
    Future<void> save(Object value) async {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      try {
        await FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .collection('day_fixes')
            .doc(day)
            .set({'planHidden': value}, SetOptions(merge: true));
      } catch (_) {
        // Still hidden (or shown) for this session.
      }
    }

    unawaited(save(ids.toList()));
    if (await _showUndo('Plan my day hidden until tomorrow')) {
      if (mounted) setState(() => _planHiddenDay = null);
      await save(FieldValue.delete());
    }
  }

  /// The X on the evening card: hidden until morning, when tomorrow's own
  /// card takes over.
  Future<void> _hideEveningFixes() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final tomorrow = today.add(const Duration(days: 1));
    setState(() => _eveningFixesHiddenDay = localDayKey(today));
    Future<void> save(bool hidden) async {
      try {
        await _fixDay(
          tomorrow,
        )?.set({'eveningHidden': hidden}, SetOptions(merge: true));
      } catch (_) {
        // Still hidden (or shown) for this session.
      }
    }

    unawaited(save(true));
    if (await _showUndo('Hidden until morning')) {
      if (mounted) setState(() => _eveningFixesHiddenDay = null);
      await save(false);
    }
  }

  /// The last 4 weeks of day_fixes: today's says whether the card is
  /// hidden and what's been logged; earlier days feed learning.
  Future<void> _loadFixHistory() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final today = DateUtils.dateOnly(DateTime.now());
    final day = localDayKey(today);
    final tomorrow = localDayKey(today.add(const Duration(days: 1)));
    try {
      final docs = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('day_fixes')
          .where(
            FieldPath.documentId,
            isGreaterThanOrEqualTo: localDayKey(
              today.subtract(const Duration(days: 28)),
            ),
          )
          // Tomorrow's holds what the evening card did.
          .where(FieldPath.documentId, isLessThanOrEqualTo: tomorrow)
          .get();
      if (!mounted) return;
      Map<String, dynamic>? on(String key) =>
          docs.docs.where((d) => d.id == key).firstOrNull?.data();
      final todays = on(day);
      final tomorrows = on(tomorrow);
      setState(() {
        _fixHistory = [
          for (final doc in docs.docs)
            if (doc.id.compareTo(day) < 0)
              if (DateTime.tryParse(doc.id) case final date?)
                (day: date, data: doc.data()),
        ];
        if (todays?['hidden'] == true) _fixesHiddenDay = day;
        if (todays?['planHidden'] case final List ids) {
          _planHiddenDay = day;
          _planHiddenIds = {...ids.whereType<String>()};
        }
        if (tomorrows?['eveningHidden'] == true) _eveningFixesHiddenDay = day;
        for (final (key, data) in [(day, todays), (tomorrow, tomorrows)]) {
          for (final kind in ((data?['kinds'] as Map?) ?? const {}).keys) {
            _fixesShown.add('$key:$kind');
          }
        }
      });
    } catch (_) {
      // No learning this time; the card still shows.
    }
  }

  /// A snackbar with Undo; true when Undo was tapped.
  Future<bool> _showUndo(String message) async {
    if (!mounted) return false;
    var undone = false;
    await showToast(
      context,
      message,
      actionLabel: 'Undo',
      onAction: () => undone = true,
    )?.closed;
    return undone;
  }

  /// Opens [fix]'s confirm sheet and applies it; [day] is the day it's for
  /// (tomorrow from the evening card).
  Future<void> _openDayFix(
    DayFix fix,
    double demandNow,
    List<_CalendarEvent> events,
    List<DailyPriority> priorities, {
    required DateTime day,
  }) async {
    _openFixDay = day;
    final tomorrow = _isTomorrow(day);
    final event = events.where((e) => e.sourceEventKey == fix.id).firstOrNull;
    final priority = priorities
        .where(
          (p) =>
              'priority:${p.reference.path}' == fix.id ||
              p.reference.path == fix.id,
        )
        .firstOrNull;
    if (fix.kind == DayFixKind.movePriority) {
      if (priority == null) return;
      final to = await showMovePrioritySheet(
        context,
        fix: fix,
        demandNow: demandNow,
        days: _expectedDemandDays(after: day),
        tomorrow: tomorrow,
      );
      if (to != null) await _movePriority(priority, to, fix.demandSaved);
      return;
    }
    if (!await showDayFixTimeSheet(
      context,
      fix: fix,
      demandNow: demandNow,
      recurring: event?.isRecurring == true,
      tomorrow: tomorrow,
    )) {
      return;
    }
    if (fix.kind == DayFixKind.addBreak) {
      await _addBreak(fix);
    } else if (event?.event case final calendarEvent?) {
      await _moveEvent(calendarEvent, fix);
    } else if (priority != null) {
      await _retimePriority(priority, fix);
    }
  }

  /// A "Break" event in Google Calendar; Undo deletes it.
  Future<void> _addBreak(DayFix fix) async {
    try {
      final created = await CalendarService.createEvent(
        title: 'Break',
        start: fix.newStart!,
        end: fix.newEnd!,
        recurrence: 'none',
      );
      await _loadTodayEvents(forceRefresh: true);
      unawaited(_logFixUsed(fix.kind));
      if (await _showUndo(
        'Break added at ${DateFormat.jm().format(fix.newStart!)}',
      )) {
        unawaited(_logFixUsed(fix.kind, undone: true));
        await CalendarService.deleteEvent(created);
        await _loadTodayEvents(forceRefresh: true);
      }
    } catch (_) {
      _showMessage("Couldn't add the break.", error: true);
    }
  }

  Future<void> _moveEvent(gcal.Event google, DayFix fix) async {
    try {
      final moved = await CalendarService.updateEvent(
        google,
        start: fix.newStart,
        end: fix.newEnd,
      );
      await _loadTodayEvents(forceRefresh: true);
      unawaited(_logFixUsed(fix.kind));
      if (await _showUndo(_movedText(fix))) {
        unawaited(_logFixUsed(fix.kind, undone: true));
        await CalendarService.updateEvent(
          moved,
          start: fix.start,
          end: fix.end,
        );
        await _loadTodayEvents(forceRefresh: true);
      }
    } catch (_) {
      _showMessage("Couldn't move ${fix.title}.", error: true);
    }
  }

  /// A timed priority to a better energy slot today.
  Future<void> _retimePriority(DailyPriority p, DayFix fix) async {
    Future<void> setStart(DailyPriority priority, DateTime start) =>
        DailyPriorityService.editPriority(
          priority,
          title: priority.title,
          date: start,
          scheduledAt: start,
          completed: priority.completed,
          reminderMinutes: priority.reminderMinutes,
          reminderTimeMinutes: priority.reminderTimeMinutes,
          // editPriority drops the end, so keep the length as its estimate.
          planning: {
            ...priority.planning,
            'minutes': fix.end!.difference(fix.start!).inMinutes,
          },
        );
    try {
      await setStart(p, fix.newStart!);
      unawaited(_logFixUsed(fix.kind));
      if (await _showUndo(_movedText(fix))) {
        unawaited(_logFixUsed(fix.kind, undone: true));
        final now = await _priorityOn(fix.newStart!, p.id);
        if (now != null) await setStart(now, fix.start!);
      }
    } catch (_) {
      _showMessage("Couldn't move ${fix.title}.", error: true);
    }
  }

  /// Today's plan for [untimed] priorities (plan_my_day.dart).
  DayPlan _planFor(List<DailyPriority> untimed, DateTime now) {
    final today = DateUtils.dateOnly(now);
    return planMyDay(
      now: now,
      wrapUp: today.add(Duration(minutes: _wrapUpMinutes)),
      items: _effortItems(today, [
        for (final e in _events)
          if (!e.isAllDay) e,
      ], _prioritySnapshot.value.data ?? const []),
      tasks: [
        for (final p in untimed)
          (
            id: p.reference.path,
            title: p.title,
            minutes: switch ((p.planning['minutes'] as num?)?.toInt()) {
              final minutes? when minutes > 0 => minutes,
              _ => 30,
            },
            effort: p.planning['effort'] as String?,
          ),
      ],
      forecast: _energyForecast(today),
    );
  }

  /// Plan my day: times for [untimed] priorities around today's events and
  /// energy (plan_my_day.dart), shown to keep, retime or skip. Times stay in
  /// Vivordo, like a time set by hand; what doesn't fit can go to tomorrow.
  Future<void> _planMyDay(List<DailyPriority> untimed, DayPlan plan) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final byId = {for (final p in untimed) p.reference.path: p};
    final now = DateTime.now();
    final choice = await showPlanMyDaySheet(
      context,
      plan: plan,
      from: now,
      until: today.add(Duration(minutes: _wrapUpMinutes)),
      // Events, and priorities that already have a time today.
      busy: [
        for (final e in _events)
          if (!e.isAllDay && e.end.isAfter(e.start))
            DateTimeRange(start: e.start, end: e.end),
        for (final p in _prioritySnapshot.value.data ?? const <DailyPriority>[])
          if (p.sourceStart case final start?
              when !p.completed &&
                  !p.isAllDay &&
                  DateUtils.isSameDay(start, now))
            DateTimeRange(
              start: start,
              end: p.sourceEnd ?? start.add(Duration(minutes: slotMinutes(p))),
            ),
      ],
    );
    if (choice == null || !mounted) return;
    final tomorrow = today.add(const Duration(days: 1));
    Future<void> place(DailyPriority p, DateTime date, DateTime? start) =>
        DailyPriorityService.editPriority(
          p,
          title: p.title,
          date: date,
          scheduledAt: start,
          completed: p.completed,
          reminderMinutes: p.reminderMinutes,
          reminderTimeMinutes: p.reminderTimeMinutes,
        );
    final moves = [
      for (final slot in choice.slots)
        if (byId[slot.task.id] case final p?)
          (p: p, date: today, start: slot.start),
      for (final task in choice.tomorrow)
        if (byId[task.id] case final p?) (p: p, date: tomorrow, start: null),
    ];
    if (moves.isEmpty) return;
    try {
      for (final m in moves) {
        await place(m.p, m.date, m.start);
      }
    } catch (_) {
      _showMessage("Couldn't set the times.", error: true);
      return;
    }
    final set = choice.slots.length;
    final moved = choice.tomorrow.length;
    final undo = await _showUndo(
      [
        if (set > 0) set == 1 ? '1 time set' : '$set times set',
        if (moved > 0) '$moved moved to tomorrow',
      ].join(' · '),
    );
    if (!undo) {
      unawaited(markDayHelped(DayHelp.planMyDay));
      return;
    }
    try {
      for (final m in moves) {
        // Back to its own day and time (an overdue one to its old day).
        final current = await _priorityOn(m.date, m.p.id);
        if (current != null) {
          await place(current, m.p.date ?? today, m.p.sourceStart);
        }
      }
    } catch (_) {
      _showMessage("Couldn't undo the plan.", error: true);
    }
  }

  /// A priority to another day, keeping its time of day if it has one.
  Future<void> _movePriority(
    DailyPriority p,
    DateTime day,
    double saved,
  ) async {
    final from = p.date ?? DateUtils.dateOnly(DateTime.now());
    Future<void> moveTo(DailyPriority priority, DateTime to) =>
        DailyPriorityService.editPriority(
          priority,
          title: priority.title,
          date: to,
          scheduledAt: p.sourceStart == null
              ? null
              : DateTime(
                  to.year,
                  to.month,
                  to.day,
                  p.sourceStart!.hour,
                  p.sourceStart!.minute,
                ),
          completed: false,
          reminderMinutes: priority.reminderMinutes,
          reminderTimeMinutes: priority.reminderTimeMinutes,
          planning: {
            ...priority.planning,
            if (priority.planning['plannedDay'] != null)
              'plannedDay': localDayKey(to),
            if (p.sourceStart != null && p.sourceEnd != null)
              'minutes': p.sourceEnd!.difference(p.sourceStart!).inMinutes,
          },
        );
    try {
      await moveTo(p, day);
      unawaited(_logFixUsed(DayFixKind.movePriority));
      final undo = await _showUndo(
        '"${p.title}" moved to ${DateFormat('EEEE').format(day)} · '
        '−${saved.round()}',
      );
      if (undo) {
        unawaited(_logFixUsed(DayFixKind.movePriority, undone: true));
        final moved = await _priorityOn(day, p.id);
        if (moved != null) await moveTo(moved, from);
      }
    } catch (_) {
      _showMessage("Couldn't move \"${p.title}\".", error: true);
    }
  }

  Future<DailyPriority?> _priorityOn(DateTime day, String id) async =>
      (await DailyPriorityService.forDay(
        day,
      )).where((p) => p.id == id).firstOrNull;

  String _movedText(DayFix fix) =>
      '${fix.title} moved to ${DateFormat.jm().format(fix.newStart!)}'
      '${fix.demandSaved >= 0.5 ? ' · −${fix.demandSaved.round()}' : ''}';

  /// Expected Demand for the 5 days after [after], for the move-priority
  /// picker.
  Future<List<({DateTime day, double demand})>> _expectedDemandDays({
    required DateTime after,
  }) async {
    final start = DateUtils.dateOnly(after).add(const Duration(days: 1));
    final days = [for (var i = 0; i < 5; i++) start.add(Duration(days: i))];
    final results = await Future.wait([
      CalendarService.getEventsBetween(
        start,
        start.add(const Duration(days: 5)),
      ),
      for (final day in days) DailyPriorityService.forDay(day),
    ]);
    final events = [
      for (final e in results.first as List<gcal.Event>)
        ?_CalendarEvent.fromGoogle(e),
    ];
    // Only what belongs to each day: untimed priorities carried over from
    // earlier days would otherwise count on every day alike.
    List<DailyPriority> own(int i) => [
      for (final p in results[i + 1] as List<DailyPriority>)
        if (DateUtils.isSameDay(p.date, days[i]) ||
            p.planning['plannedDay'] == localDayKey(days[i]))
          p,
    ];
    return [
      for (final (i, day) in days.indexed)
        (
          day: day,
          demand: buildDayEffort(
            now: day,
            from: day,
            until: day.add(const Duration(days: 1)),
            wrapUp: day.add(Duration(minutes: _wrapUpMinutes)),
            items: _effortItems(day, [
              for (final e in events)
                if (!e.isAllDay && DateUtils.isSameDay(e.start, day)) e,
            ], own(i)),
            untimedOpen: _untimedOpen(day, own(i)),
          ).demand,
        ),
    ];
  }

  Widget _buildWatchStrip(BackToBackEventBlock block) {
    final colors = context.vivordoColors;
    final longest = block.events.fold<int>(
      1,
      (most, e) => math.max(most, e.end.difference(e.start).inMinutes),
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: colors.cardMuted,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                CupertinoIcons.exclamationmark_triangle,
                color: MyDayScreen.purple,
                size: 17,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${block.events.length} events back to back from ${formatClock(block.start)}',
                  style: const TextStyle(
                    color: MyDayScreen.purple,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Sized by length (none under 45% of the longest, so a short
              // one still fits its name), each with when it starts.
              for (final event in block.events)
                Expanded(
                  flex: math.max(
                    event.end.difference(event.start).inMinutes,
                    (longest * .45).round(),
                  ),
                  child: _WatchSegment(
                    event.title,
                    formatClock(event.start),
                    color: MyDayScreen.purple,
                  ),
                ),
              Expanded(
                flex: (longest * .45).round(),
                child: _WatchSegment(
                  'Reset',
                  formatClock(block.end),
                  color: timelineOpenGreen,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Protect a 10-min reset after ${block.events.last.title}',
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Future<void> _openCalendar() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MonthCalendarScreen()),
    );
    if (mounted) await _loadTodayEvents();
  }

  Widget _buildNowCard(
    List<_CalendarEvent> timedEvents,
    BackToBackEventBlock? watchItem,
  ) {
    final colors = context.vivordoColors;
    if (_isLoading && _calendarLoadedAt == null && !_eventsFromSnapshot) {
      return Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: colors.border,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              'Checking your calendar',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      );
    }
    final now = DateTime.now();
    // Placed priorities take up time too, as on the timeline; done ones
    // free it.
    final eventKeys = {for (final e in _events) e.sourceEventKey};
    final busy =
        <({String title, DateTime start, DateTime end, VoidCallback onTap})>[
          for (final e in timedEvents)
            (
              title: e.title,
              start: e.start,
              end: e.end,
              onTap: () => _handleEventTap(e),
            ),
        ];
    for (final p in _prioritySnapshot.value.data ?? const <DailyPriority>[]) {
      final start = p.sourceStart;
      final key = _linkedKey(p);
      if (start == null ||
          p.completed ||
          p.isAllDay ||
          !DateUtils.isSameDay(start, now) ||
          eventKeys.contains(key) ||
          key?.startsWith('unresolved:') == true) {
        continue;
      }
      busy.add((
        title: p.title,
        start: start,
        end: p.timelineEnd!,
        onTap: () => _editPriority(p),
      ));
    }
    busy.sort((a, b) => a.start.compareTo(b.start));
    final current = busy
        .where((e) => !e.start.isAfter(now) && e.end.isAfter(now))
        .firstOrNull;
    final next = busy.where((e) => e.start.isAfter(now)).firstOrNull;
    final noCalendar = !_calendarConnected;
    // Past the end-of-day time with nothing left: one line, so the evening
    // brief leads.
    final today = DateUtils.dateOnly(now);
    if (!noCalendar &&
        current == null &&
        next == null &&
        !now.isBefore(today.add(Duration(minutes: _wrapUpMinutes)))) {
      final first = _tomorrowFirst();
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: const BoxDecoration(
                color: timelineDoneGreen,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Done for today',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (first != null)
              Text(
                'Tomorrow ${formatClock(first.start)}',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
          ],
        ),
      );
    }
    final (title, detail) = noCalendar
        ? ('No calendar connected', 'Your events and openings show up here')
        : current != null
        ? (
            current.title,
            'Now · ends ${formatClock(current.end)} · ${formatSpan(current.end.difference(now))} left',
          )
        : next != null
        ? (
            'Free until ${formatClock(next.start)}',
            '${formatSpan(next.start.difference(now))} open',
          )
        : ('Free now', 'No more events today');
    final upNext = next != null
        ? 'Next: ${next.title} at ${formatClock(next.start)}'
        : current != null
        ? 'Nothing after this today'
        : null;
    return Column(
      children: [
        InkWell(
          onTap: current?.onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: noCalendar
                        ? colors.textSecondary
                        : current == null
                        ? timelineDoneGreen
                        : const Color(0xFFFF9F0A),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      if (upNext != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          upNext,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (noCalendar) ...[
                  const SizedBox(width: 8),
                  TimelinePill(
                    'Connect',
                    color: VivordoTheme.brand,
                    onTap: _openConnections,
                  ),
                ] else if (current == null) ...[
                  const SizedBox(width: 8),
                  TimelinePill(
                    'Plan it',
                    color: timelineOpenGreen,
                    onTap: () => _planSlot(now, next?.start),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (watchItem != null) _buildWatchStrip(watchItem),
      ],
    );
  }

  /// Open priorities shown before "N more".
  static const _shownPriorities = 4;

  /// Today's plan: habits as a strip of chips, then the first few open
  /// priorities, with the rest a tap away.
  Widget _buildPriorities() => ListenableBuilder(
    listenable: Listenable.merge([
      _prioritySnapshot,
      _habitSnapshot,
      _templateSnapshot,
    ]),
    builder: (context, _) {
      final colors = context.vivordoColors;
      final snapshot = _prioritySnapshot.value;
      final habits = _habitSnapshot.value.data ?? const <DailyPriority>[];
      final priorities = snapshot.data ?? const <DailyPriority>[];
      final open = priorities.where((p) => !p.completed).toList();
      final done = priorities.where((p) => p.completed).toList();
      final hidden = open.length - _shownPriorities;
      // Today's own come first; what was carried over from earlier days
      // follows under one quiet heading, so old items don't bury the day.
      final (:ordered, :carried) = carriedLast(open, _priorityDay);
      final shown = ordered.take(_shownPriorities).toList();
      final carriedShown = carried.isNotEmpty && shown.contains(carried.first);
      // Plan my day: open priorities with no time today (overdue ones
      // included), while there's still day before the wrap-up time.
      final now = DateTime.now();
      final untimed = _untimedToday(now);
      // Only when at least one of them fits today.
      final plan =
          untimed.isEmpty ||
              !now.isBefore(
                DateUtils.dateOnly(now).add(Duration(minutes: _wrapUpMinutes)),
              )
          ? null
          : _planFor(untimed, now);
      final hiddenToday =
          _planHiddenDay == localDayKey(now) &&
          untimed.every((p) => _planHiddenIds.contains(p.reference.path));
      final canPlan = plan != null && plan.placed.isNotEmpty && !hiddenToday;
      Widget row(DailyPriority priority) => CheckOff(
        key: ValueKey(priority.reference.path),
        completed: priority.completed,
        onToggle: () => _togglePriority(priority),
        builder: (context, checked, toggle) => _PriorityRow(
          priority: priority,
          checked: checked,
          onToggle: toggle,
          onDelete: () => _deletePriority(priority),
          onDeleteAll: priority.templateId == null
              ? null
              : () => _deleteRepeats(priority.templateId!),
          onEdit: () => _editPriority(priority),
        ),
      );
      const divider = Divider(height: 1, indent: 54, endIndent: 16);

      final Widget body;
      if (snapshot.connectionState == ConnectionState.waiting &&
          !snapshot.hasData) {
        body = const SizedBox(
          height: 72,
          child: Center(child: CupertinoActivityIndicator()),
        );
      } else if (snapshot.hasError) {
        body = Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: Column(
            children: [
              Text(
                'Could not load today’s priorities',
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.textSecondary),
              ),
              // Reconnects the priority listeners.
              TextButton(
                onPressed: _connectPriorities,
                child: const Text('Try again'),
              ),
            ],
          ),
        );
      } else {
        body = Column(
          children: [
            for (final priority in shown) ...[
              if (carriedShown && identical(priority, carried.first))
                InkWell(
                  onTap: _openAllPriorities,
                  child: Container(
                    color: colors.cardMuted,
                    padding: const EdgeInsets.fromLTRB(18, 9, 16, 9),
                    child: Row(
                      children: [
                        Expanded(
                          child: _SubLabel('Carried over · ${carried.length}'),
                        ),
                        const Text(
                          'Review',
                          style: TextStyle(
                            color: MyDayScreen.purple,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              row(priority),
              divider,
            ],
            if (hidden > 0) ...[
              // It opens the Priorities screen, so it says so and points
              // there, rather than looking like it expands in place.
              _ListAction(
                icon: CupertinoIcons.list_bullet,
                label: carried.isEmpty || carriedShown
                    ? 'See all ${open.length}'
                    : 'See all ${open.length} · '
                          '${carried.length} carried over',
                muted: true,
                leaves: true,
                onTap: _openAllPriorities,
              ),
              const Divider(height: 1),
            ],
            if (canPlan) ...[
              // Swipe left to hide it for today.
              SwipeToDelete(
                actionLabel: 'Hide',
                actionIcon: CupertinoIcons.eye_slash,
                actionColor: const Color(0xFF8E8E93),
                confirmTitle: null,
                onDelete: () => _hidePlanMyDay(untimed),
                child: _ListAction(
                  icon: CupertinoIcons.calendar_badge_plus,
                  label: 'Plan my day · ${untimed.length} without a time',
                  // Planned again from the moment it's opened.
                  onTap: () =>
                      _planMyDay(untimed, _planFor(untimed, DateTime.now())),
                ),
              ),
              const Divider(height: 1),
            ],
            _ListAction(
              icon: CupertinoIcons.add,
              label: 'Add a priority',
              onTap: _addManualPriority,
            ),
            if (done.isNotEmpty) ...[
              const Divider(height: 1),
              _ListAction(
                icon: _showCompleted
                    ? CupertinoIcons.chevron_down
                    : CupertinoIcons.chevron_right,
                label: '${done.length} completed',
                muted: true,
                onTap: () => setState(() => _showCompleted = !_showCompleted),
              ),
              if (_showCompleted)
                for (final priority in done) ...[divider, row(priority)],
            ],
          ],
        );
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: _SectionLabel('Today’s plan')),
              TextButton(
                onPressed: _openAllPriorities,
                child: const Text('View all'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (habits.isNotEmpty) ...[
                  _habitStrip(habits),
                  const Divider(height: 1),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 16, 2),
                  child: Row(
                    children: [
                      const Expanded(child: _SubLabel('Priorities')),
                      if (priorities.isNotEmpty)
                        Text(
                          '${done.length} of ${priorities.length}',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
                body,
              ],
            ),
          ),
        ],
      );
    },
  );

  /// Habits as one row of chips, labelled; the label opens them for editing.
  Widget _habitStrip(List<DailyPriority> habits) {
    final done = habits.where((h) => h.completed).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 0, 10),
      child: Row(
        children: [
          Semantics(
            button: true,
            label: 'Habits, $done of ${habits.length} done. Edit habits',
            excludeSemantics: true,
            child: InkWell(
              onTap: () => _openAllPriorities(repeating: true),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _SubLabel('Habits'),
                  Text(
                    '$done of ${habits.length}',
                    style: TextStyle(
                      color: context.vivordoColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: HabitChips(
              habits: habits,
              templates: _templateSnapshot.value.data ?? const {},
              today: _priorityDay,
              onChanged: _setHabitCount,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openAllPriorities({bool repeating = false}) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AllPrioritiesScreen(
            startOnRepeating: repeating,
            onAdd: (sheetContext) =>
                _addManualPriority(sheetContext: sheetContext),
            onEdit: (sheetContext, priority) =>
                _editPriority(priority, sheetContext: sheetContext),
          ),
        ),
      );

  Future<void> _setHabitCount(DailyPriority habit, int count) async {
    try {
      await DailyPriorityService.setHabitCount(habit, count);
    } catch (error) {
      debugPrint('Habit update failed: $error');
      _showMessage("Couldn't update the habit. Try again.", error: true);
    }
  }

  Future<void> _togglePriority(DailyPriority priority) async {
    try {
      await DailyPriorityService.setCompleted(priority, !priority.completed);
    } catch (error) {
      debugPrint('Toggle priority failed: $error');
      _showMessage("Couldn't update the priority. Try again.", error: true);
    }
  }

  Future<void> _deletePriority(DailyPriority priority) async {
    try {
      await DailyPriorityService.delete(priority);
    } catch (error) {
      debugPrint('Delete priority failed: $error');
      _showMessage("Couldn't delete the priority. Try again.", error: true);
    }
  }

  /// Stops a repeating priority, removing its copies from today on.
  Future<void> _deleteRepeats(String templateId) async {
    try {
      await DailyPriorityService.deleteSchedule(templateId);
    } catch (error) {
      debugPrint('Delete repeating priority failed: $error');
      _showMessage("Couldn't delete the priority. Try again.", error: true);
    }
  }

  Future<void> _editPriority(
    DailyPriority priority, {
    BuildContext? sheetContext,
  }) async {
    final result = await showEditPrioritySheet(
      sheetContext ?? context,
      priority,
    );
    if (result == null || !mounted) return;
    try {
      final templateId = priority.templateId;
      if (result.deleteRequested) {
        await (result.deleteAll && templateId != null
            ? DailyPriorityService.deleteSchedule(templateId)
            : DailyPriorityService.delete(priority));
        return;
      }
      if (result.habit && templateId != null) {
        // Made a habit: that changes the whole schedule, not this day.
        await DailyPriorityService.updateSchedule(
          templateId,
          title: result.title,
          habit: true,
          target: result.target,
          reminderTimeMinutes: result.reminderTimeMinutes,
        );
        return;
      }
      final destination = await DailyPriorityService.editPriority(
        priority,
        title: result.title,
        planning: result.planning,
        date: result.date,
        scheduledAt: result.scheduledAt,
        completed: result.completed,
        reminderMinutes: result.reminderMinutes,
        reminderTimeMinutes: result.reminderTimeMinutes,
        recurrence: result.recurrence,
        selectedWeekdays: result.selectedWeekdays,
        recurrenceEnd: result.repeatEnd,
      );
      final linkedKey = _linkedKey(priority);
      if (linkedKey != null &&
          (linkedKey.startsWith('google:') ||
              linkedKey.startsWith('outlook:'))) {
        final linked = _events
            .where((e) => e.sourceEventKey == linkedKey)
            .firstOrNull;
        if (linked != null) {
          final start = result.scheduledAt ?? DateUtils.dateOnly(result.date);
          await CalendarService.updateEvent(
            linked.event,
            title: result.title,
            start: start,
            end: result.scheduledAt == null
                ? start.add(const Duration(days: 1))
                : start.add(
                    Duration(
                      minutes:
                          (result.planning['minutes'] as num?)?.toInt() ??
                          linked.end.difference(linked.start).inMinutes,
                    ),
                  ),
            isAllDay: result.scheduledAt == null,
          );
          await _loadTodayEvents(forceRefresh: true);
        } else {
          _showMessage(
            'Priority saved. Its linked calendar event was not available to update.',
          );
        }
      } else if (result.addToCalendar &&
          linkedKey == null &&
          destination != null) {
        await _addPriorityCalendarEvent(result, reference: destination);
      }
    } catch (error) {
      debugPrint('Edit priority failed: $error');
      const message = "Couldn't update the priority. Try again.";
      if (sheetContext != null && sheetContext.mounted) {
        showToast(sheetContext, message, kind: ToastKind.error);
      } else {
        _showMessage(message, error: true);
      }
    }
  }

  Future<void> _addManualPriority({BuildContext? sheetContext}) async {
    final draft = await showAddPrioritySheet(sheetContext ?? context);
    if (draft == null || !mounted) return;
    await _saveManualPriority(draft);
  }

  /// A burnout or training-load alert is showing under the brief.
  bool get _goEasy => goEasy(
    burnout: _burnoutSnapshot.value.data?.level,
    trainingLoad: _trainingLoadSnapshot.value.data?.state,
  );

  /// Today's open priorities with no time today (overdue ones included).
  List<DailyPriority> _untimedToday(DateTime now) => [
    for (final p in _prioritySnapshot.value.data ?? const <DailyPriority>[])
      if (!p.completed &&
          !p.habit &&
          !p.isAllDay &&
          (p.sourceStart == null || !DateUtils.isSameDay(p.sourceStart, now)))
        p,
  ];

  /// Opens the sheet for an open slot starting at [start]: the priorities
  /// waiting for a time that fit it, or a new priority or event.
  Future<void> _planSlot(DateTime start, [DateTime? end]) async {
    final result = await showPlanSlotSheet(
      context,
      start: start,
      end: end,
      waiting: _untimedToday(DateTime.now()),
    );
    if (!mounted) return;
    switch (result) {
      case SlotPick pick:
        await _putInSlot(pick);
      case PriorityDraft draft:
        await _saveManualPriority(draft);
      case CalendarEventDraft draft:
        await _saveGoogleEvent(draft);
    }
  }

  /// A waiting priority gets the slot's time, in Vivordo only (like Plan my
  /// day), with an undo back to its own day and time.
  Future<void> _putInSlot(SlotPick pick) async {
    final p = pick.priority;
    final today = DateUtils.dateOnly(pick.start);
    Future<void> place(DailyPriority q, DateTime date, DateTime? start) =>
        DailyPriorityService.editPriority(
          q,
          title: q.title,
          date: date,
          scheduledAt: start,
          completed: q.completed,
          reminderMinutes: q.reminderMinutes,
          reminderTimeMinutes: q.reminderTimeMinutes,
        );
    try {
      await place(p, today, pick.start);
    } catch (_) {
      _showMessage("Couldn't set the time.", error: true);
      return;
    }
    if (!await _showUndo(
      '${p.title} at ${DateFormat('h:mm a').format(pick.start)}',
    )) {
      return;
    }
    try {
      final current = await _priorityOn(today, p.id);
      if (current != null) await place(current, p.date ?? today, p.sourceStart);
    } catch (_) {
      _showMessage("Couldn't undo the time.", error: true);
    }
  }

  Future<void> _saveManualPriority(PriorityDraft draft) async {
    final String? warning;
    try {
      warning = await savePriorityDraft(draft);
    } catch (error) {
      debugPrint('Add priority failed: $error');
      _showMessage("Couldn't add the priority. Try again.", error: true);
      return;
    }
    if (warning != null) _showMessage(warning);
    if (draft.addToCalendar && mounted) {
      await _loadTodayEvents(forceRefresh: true);
    }
  }

  Future<void> _addPriorityCalendarEvent(
    PriorityDraft draft, {
    required DocumentReference<Map<String, dynamic>> reference,
  }) async {
    final warning = await addPriorityCalendarEvent(draft, reference: reference);
    if (warning != null) _showMessage(warning);
    if (mounted) await _loadTodayEvents(forceRefresh: true);
  }

  String? _linkedKey(DailyPriority priority) {
    for (final event in _events) {
      final calendarEvent = event.event;
      final series = calendarEvent.recurringEventId;
      if (event.sourceEventKey == priority.sourceEventKey ||
          (series != null &&
              (CalendarService.isOutlook(calendarEvent)
                      ? series
                      : 'google:$series') ==
                  priority.sourceEventKey) ||
          calendarEvent
                  .extendedProperties
                  ?.private?['vivordoPriorityReference'] ==
              priority.reference.path) {
        return event.sourceEventKey;
      }
    }
    if (priority.sourceEventKey == null &&
        _events.any(
          (event) =>
              event.isPriorityLinked &&
              event.title.trim().toLowerCase() ==
                  priority.title.trim().toLowerCase() &&
              event.start == priority.sourceStart,
        )) {
      // Old exports have no stable backlink. Exclude ambiguous extra work and
      // disclose the unresolved link rather than counting the same task twice.
      return 'unresolved:${priority.id}';
    }
    return priority.sourceEventKey;
  }

  /// Events and timed priorities in one list, with the gaps between them.
  /// A priority linked to an event shares that event's row.
  /// A priority dropped on the full-day timeline starts at [start] today;
  /// one whose bottom edge was dragged keeps its start and lasts [minutes].
  Future<void> _placePriority(
    String path,
    DateTime? start, {
    int? minutes,
  }) async {
    final p = (_prioritySnapshot.value.data ?? const <DailyPriority>[])
        .where((p) => p.reference.path == path)
        .firstOrNull;
    final at = start ?? p?.sourceStart;
    if (p == null || at == null) return;
    try {
      await DailyPriorityService.editPriority(
        p,
        title: p.title,
        date: DateUtils.dateOnly(at),
        scheduledAt: at,
        completed: p.completed,
        reminderMinutes: p.reminderMinutes,
        reminderTimeMinutes: p.reminderTimeMinutes,
        planning: minutes == null ? null : {...p.planning, 'minutes': minutes},
      );
    } catch (_) {
      if (mounted) _showMessage("Couldn't set the time.", error: true);
    }
  }

  Widget _buildTimeline() => ListenableBuilder(
    listenable: Listenable.merge([
      _prioritySnapshot,
      _briefSnapshot,
      _capacitySnapshot,
    ]),
    builder: (context, _) {
      final snapshot = _prioritySnapshot.value;
      if (_isLoading && _calendarLoadedAt == null && !_eventsFromSnapshot) {
        return _SectionCard(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Loading today’s plan',
              style: TextStyle(
                color: context.vivordoColors.textSecondary,
                fontSize: 15,
              ),
            ),
          ),
        );
      }
      final colors = context.vivordoColors;
      final now = DateTime.now();
      final eventKeys = {for (final e in _events) e.sourceEventKey};
      final byEvent = <String, DailyPriority>{};
      final items = <AgendaItem<_TimelineItem>>[];
      for (final priority in snapshot.data ?? const <DailyPriority>[]) {
        final key = _linkedKey(priority);
        if (key != null && eventKeys.contains(key)) {
          byEvent[key] = priority;
          continue;
        }
        final start = priority.sourceStart;
        if (key?.startsWith('unresolved:') == true ||
            priority.isAllDay ||
            start == null ||
            !DateUtils.isSameDay(start, now)) {
          continue;
        }
        items.add(
          AgendaItem(
            (event: null, priority: priority),
            start,
            priority.timelineEnd!,
          ),
        );
      }
      for (final event in _events.where((e) => !e.isAllDay)) {
        items.add(
          AgendaItem(
            (event: event, priority: byEvent[event.sourceEventKey]),
            event.start,
            event.end,
          ),
        );
      }
      final earlier = items.where((i) => !i.end.isAfter(now)).toList()
        ..sort((a, b) => a.start.compareTo(b.start));
      final agenda = buildDayAgenda(now, items);
      final allDay = _events.where((e) => e.isAllDay).toList();
      final today = DateUtils.dateOnly(now);
      final energy = _energyForecast(today);
      final fits = {
        if (energy != null)
          for (final fit in fitDayToEnergy(
            forecast: energy,
            items: _effortItems(
              today,
              _events,
              snapshot.data ?? const <DailyPriority>[],
            ),
            now: now,
          ))
            fit.id: fit,
      };
      if (energy != null) {
        final evening = !now.isBefore(
          today.add(Duration(minutes: _wrapUpMinutes)),
        );
        latestEnergy = (
          text: energyContext(
            today: energy,
            fits: fits.values.toList(),
            tomorrow: evening
                ? tomorrowEnergyForecast(
                    tonight: energy,
                    today: today,
                    nights: _briefSnapshot.value.data?.sleepNights ?? const [],
                    schedule: _sleepSchedule,
                  )
                : null,
          ),
          at: now,
        );
      }

      Widget itemRow(AgendaItem<_TimelineItem> entry, {bool past = false}) {
        final event = entry.item.event;
        final priority = entry.item.priority;
        final knownLength =
            event != null ||
            priority!.sourceEnd != null ||
            priority.planning['minutes'] is num;
        final fit = past
            ? null
            : fits[event?.sourceEventKey ??
                  'priority:${priority!.reference.path}'];
        final phase = past ? null : energy?.phaseAt(entry.start);
        final suggested = fit?.suggestedStart;
        final reaction = past && event != null
            ? _reactions[event.sourceEventKey]
            : null;
        // Upcoming repeating meetings that usually raise or lower your heart rate.
        final pattern =
            past ||
                event == null ||
                !_cognitiveInput(event).contributesToSchedule
            ? null
            : _patterns.bySeries[seriesKeyFor(event.event.recurringEventId)];
        // A clash Vivordo can move: one tap opens the confirm sheet.
        final canMove =
            fit != null &&
            fit.kind == EnergyFitKind.clash &&
            fit.movable &&
            suggested != null &&
            (event != null ? !event.isPriorityLinked : !priority!.completed);
        return TimelineRow(
          start: entry.start,
          title: event?.title ?? priority!.title,
          detail: [
            if (priority != null) 'Priority',
            if (knownLength) formatSpan(entry.end.difference(entry.start)),
            if (fit?.kind == EnergyFitKind.goodFit)
              'in ${energyPhasePhrase(fit!.phase)} ✓',
          ].join(' · '),
          energyColor: phase == null ? null : energyPhaseColor(phase),
          energyNote: fit?.kind == EnergyFitKind.clash
              ? 'Lands in ${energyPhasePhrase(fit!.phase)}'
              : null,
          energyAction: canMove
              ? energyMoveHint(
                  suggested,
                  energy!,
                ).replaceFirst('Try', 'Move to')
              : null,
          onEnergyAction: !canMove
              ? null
              : () => _openDayFix(
                  DayFix(
                    kind: DayFixKind.energySlot,
                    id: fit.id,
                    title: fit.item.event.title,
                    demandSaved: 0,
                    start: fit.item.event.start,
                    end: fit.item.event.end,
                    newStart: suggested,
                  ),
                  0,
                  _events,
                  snapshot.data ?? const <DailyPriority>[],
                  day: DateUtils.dateOnly(DateTime.now()),
                ),
          footer: reaction != null
              ? BodyReactionChip(reaction: reaction)
              : pattern != null
              ? MeetingPatternTag(
                  pattern: pattern,
                  onTap: () => showMeetingPatternSheet(
                    context,
                    title: event!.title,
                    pattern: pattern,
                  ),
                )
              : null,
          color: priority != null ? timelineDoneGreen : event!.color,
          past: past,
          completed: priority?.completed,
          onToggle: priority == null ? null : () => _togglePriority(priority),
          onTap: event != null
              ? () => _handleEventTap(event)
              : () => _editPriority(priority!),
        );
      }

      // What a regular row says about an item, as the one chip its block
      // on the full-day timeline has room for.
      DayGridChip? chipFor(AgendaItem<_TimelineItem> entry) {
        final event = entry.item.event;
        final priority = entry.item.priority;
        final dark = Theme.of(context).brightness == Brightness.dark;
        DayGridChip tinted(
          String label,
          IconData icon,
          ({Color accent, Color fg, Color bg}) style, {
          VoidCallback? onTap,
        }) => DayGridChip(
          label: label,
          icon: icon,
          foreground: dark ? style.accent : style.fg,
          background: dark ? style.accent.withValues(alpha: .18) : style.bg,
          onTap: onTap,
        );
        if (!entry.end.isAfter(now)) {
          // Done with: how your body took it.
          final reaction = event == null
              ? null
              : _reactions[event.sourceEventKey];
          final style = reaction == null
              ? null
              : bodyReactionStyle(reaction.level);
          return style == null
              ? null
              : tinted(style.label, style.icon, (
                  accent: style.accent,
                  fg: style.fg,
                  bg: style.bg,
                ));
        }
        final fit =
            fits[event?.sourceEventKey ??
                'priority:${priority!.reference.path}'];
        final suggested = fit?.suggestedStart;
        if (fit != null && fit.kind == EnergyFitKind.clash) {
          // Short, so the time to move to is never the part cut off.
          final phase = switch (fit.phase) {
            EnergyPhase.groggy => 'your groggy start',
            EnergyPhase.windDown => 'your wind-down',
            _ => 'your dip',
          };
          final canMove =
              fit.movable &&
              suggested != null &&
              (event != null ? !event.isPriorityLinked : !priority!.completed);
          if (!canMove) {
            return DayGridChip(
              label: 'Lands in $phase',
              foreground: dark ? colors.warning : const Color(0xFF8A5200),
              background: dark
                  ? colors.warning.withValues(alpha: .18)
                  : const Color(0xFFFFF1DC),
            );
          }
          // What is wrong and the tap that fixes it, in one.
          return DayGridChip(
            label:
                'In $phase · Move to ${DateFormat.jm().format(suggested).replaceAll(':00', '')}',
            foreground: Colors.white,
            background: MyDayScreen.purple,
            onTap: () => _openDayFix(
              DayFix(
                kind: DayFixKind.energySlot,
                id: fit.id,
                title: fit.item.event.title,
                demandSaved: 0,
                start: fit.item.event.start,
                end: fit.item.event.end,
                newStart: suggested,
              ),
              0,
              _events,
              snapshot.data ?? const <DailyPriority>[],
              day: DateUtils.dateOnly(DateTime.now()),
            ),
          );
        }
        if (fit != null && fit.kind == EnergyFitKind.goodFit) {
          return DayGridChip(
            label: 'in ${energyPhasePhrase(fit.phase)} ✓',
            foreground: colors.success,
            background: Colors.transparent,
          );
        }
        // A repeating meeting that usually raises or lowers your heart rate.
        final pattern =
            event == null || !_cognitiveInput(event).contributesToSchedule
            ? null
            : _patterns.bySeries[seriesKeyFor(event.event.recurringEventId)];
        if (pattern == null) return null;
        final style = patternStyle(pattern);
        return tinted(
          style.tag,
          style.icon,
          (accent: style.accent, fg: style.fg, bg: style.bg),
          onTap: () => showMeetingPatternSheet(
            context,
            title: event!.title,
            pattern: pattern,
          ),
        );
      }

      final onlyEvents = earlier.every((i) => i.item.priority == null);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (allDay.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final event in allDay)
                  TimelinePill(
                    'All day · ${event.title}',
                    color: MyDayScreen.purple,
                    onTap: () => _handleEventTap(event),
                  ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          if (DuoPose.of(context).twoPane)
            // Tall enough to fill the pane once the brief scrolls away.
            DayGrid(
              day: today,
              now: now,
              height: math.max(320, MediaQuery.sizeOf(context).height - 170),
              blocks: [
                for (final entry in items)
                  DayGridBlock(
                    id:
                        entry.item.event?.sourceEventKey ??
                        entry.item.priority!.reference.path,
                    title:
                        entry.item.event?.title ?? entry.item.priority!.title,
                    start: entry.start,
                    end: entry.end,
                    color: entry.item.event?.color ?? timelineDoneGreen,
                    onTap: entry.item.event != null
                        ? () => _handleEventTap(entry.item.event!)
                        : () => _editPriority(entry.item.priority!),
                    // A priority with its own length; a calendar event's
                    // times belong to the calendar.
                    resizable:
                        entry.item.event == null &&
                        entry.item.priority!.sourceEnd == null &&
                        !entry.item.priority!.completed,
                    chip: chipFor(entry),
                  ),
              ],
              onDrop: (drag, start) => _placePriority(drag.id, start),
              onResize: (id, minutes) =>
                  _placePriority(id, null, minutes: minutes),
            )
          else
            _SectionCard(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    if (earlier.isNotEmpty)
                      _ListAction(
                        icon: _showEarlier
                            ? CupertinoIcons.chevron_down
                            : CupertinoIcons.chevron_right,
                        label:
                            '${earlier.length} earlier ${onlyEvents ? (earlier.length == 1 ? 'event' : 'events') : (earlier.length == 1 ? 'item' : 'items')}',
                        muted: true,
                        onTap: () =>
                            setState(() => _showEarlier = !_showEarlier),
                      ),
                    if (_showEarlier)
                      for (final entry in earlier) itemRow(entry, past: true),
                    TimelineNowLine(now),
                    for (final entry in agenda)
                      switch (entry) {
                        AgendaItem<_TimelineItem>() => itemRow(entry),
                        AgendaOpening<_TimelineItem>(
                          :final start,
                          :final end,
                        ) =>
                          TimelineOpeningRow(
                            start: start,
                            label: end == null
                                ? 'Open · rest of day'
                                : 'Open · ${formatSpan(end.difference(start))}',
                            onPlan: () => _planSlot(start, end),
                          ),
                        AgendaBreak<_TimelineItem>(:final minutes) =>
                          TimelineBreakRow(minutes),
                      },
                    if (agenda.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          'Nothing else on your timeline today.',
                          style: TextStyle(color: colors.textSecondary),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}

typedef _TimelineItem = ({_CalendarEvent? event, DailyPriority? priority});

class _WatchSegment extends StatelessWidget {
  const _WatchSegment(this.title, this.time, {required this.color});

  final String title;
  final String time;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(right: 3),
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(
          time,
          maxLines: 1,
          style: TextStyle(color: color.withValues(alpha: .75), fontSize: 10),
        ),
      ],
    ),
  );
}

class _ListAction extends StatelessWidget {
  const _ListAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.muted = false,
    this.leaves = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool muted;

  /// It opens another screen: a chevron on the right.
  final bool leaves;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 16, 12),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: muted ? colors.textSecondary : MyDayScreen.purple,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (leaves)
              Icon(
                CupertinoIcons.chevron_right,
                size: 18,
                color: colors.textSecondary,
              ),
          ],
        ),
      ),
    );
  }
}

/// A label inside a card, smaller than [_SectionLabel].
class _SubLabel extends StatelessWidget {
  const _SubLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w800,
      color: context.vivordoColors.textSecondary,
    ),
  );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w800,
      color: context.vivordoColors.textSecondary,
    ),
  );
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: context.vivordoColors.card,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.black.withValues(alpha: .07)),
    ),
    child: child,
  );
}

@visibleForTesting
Widget priorityRowForTesting({
  required DailyPriority priority,
  required Future<void> Function() onDelete,
  VoidCallback? onEdit,
}) => _PriorityRow(
  priority: priority,
  onToggle: () {},
  onDelete: onDelete,
  onEdit: onEdit,
);

class _PriorityRow extends StatelessWidget {
  const _PriorityRow({
    required this.priority,
    required this.onToggle,
    required this.onDelete,
    this.checked,
    this.onDeleteAll,
    this.onEdit,
  });

  final DailyPriority priority;

  /// Shown as done; ahead of [priority] while its check-off plays.
  final bool? checked;
  final VoidCallback onToggle;
  final Future<void> Function() onDelete;

  /// Stops a repeating priority; null for one that doesn't repeat.
  final Future<void> Function()? onDeleteAll;
  final VoidCallback? onEdit;

  String? get _timeLabel {
    final start = priority.sourceStart;
    final end = priority.sourceEnd;
    if (start == null) return null;
    if (priority.isAllDay) return 'All day';
    if (end == null) return DateFormat('h:mm a').format(start);
    return '${DateFormat('h:mm').format(start)}–${DateFormat('h:mm a').format(end)}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final completed = checked ?? priority.completed;
    final today = DateTime.now();
    final overdue = overdueSince(priority, today);
    // A carried-over priority says where it came from under its title,
    // instead of its time.
    final pill = overdue != null ? null : _timeLabel;
    const pillColor = MyDayScreen.purple;
    final pillBadge = pill == null
        ? null
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: pillColor.withValues(alpha: .12),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
              pill,
              style: TextStyle(
                color: pillColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          );
    final stacked = MediaQuery.textScalerOf(context).scale(15) > 20;
    return SwipeToDelete(
      onTap: onEdit,
      onDelete: onDelete,
      onDeleteAll: onDeleteAll,
      confirmTitle: 'Delete priority?',
      confirmMessage: priorityDeleteMessage(
        priority.title,
        manual: priority.source == 'manual',
      ),
      // The circle's 44 pt hit area takes 8 pt from the row's padding, and
      // the title and pill pad back what it took, so nothing moves.
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 3, 14, 3),
        child: Row(
          children: [
            Semantics(
              container: true,
              button: true,
              checked: completed,
              label: completed ? 'Mark not complete' : 'Mark complete',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: onToggle,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: onToggle,
                      customBorder: const CircleBorder(),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: completed
                              ? const Color(0xFF54C75B)
                              : Colors.transparent,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: completed
                                ? const Color(0xFF54C75B)
                                : MyDayScreen.muted,
                            width: 2,
                          ),
                        ),
                        child: completed
                            ? const Icon(
                                CupertinoIcons.checkmark,
                                color: Colors.white,
                                size: 18,
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      priority.title,
                      style: TextStyle(
                        color: completed
                            ? colors.textSecondary
                            : colors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        decoration: completed
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    // Red, so a late one still stands out in its quiet group.
                    if (overdue != null)
                      Text(
                        overdueLabel(overdue, today),
                        style: TextStyle(
                          color: colors.danger,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    // At large text the pill goes under the title, so the
                    // title keeps the row's width.
                    if (pillBadge != null && stacked) ...[
                      const SizedBox(height: 4),
                      pillBadge,
                    ],
                  ],
                ),
              ),
            ),
            if (pillBadge != null && !stacked) ...[
              const SizedBox(width: 10),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: pillBadge,
              ),
            ],
            // Unfolded, the timeline is across the hinge: drag this onto a
            // time there.
            if (DuoPose.of(context).twoPane && !completed)
              Draggable<DayGridDrag>(
                // The drop lands at the finger, not the grip's corner.
                dragAnchorStrategy: pointerDragAnchorStrategy,
                data: DayGridDrag(
                  id: priority.reference.path,
                  title: priority.title,
                  minutes: priorityMinutes(priority) ?? 30,
                ),
                feedback: Material(
                  color: Colors.transparent,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 260),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: MyDayScreen.purple,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      priority.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                child: Semantics(
                  label: 'Drag onto the timeline',
                  child: const Padding(
                    padding: EdgeInsets.fromLTRB(10, 8, 0, 8),
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      color: MyDayScreen.muted,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CalendarEvent {
  const _CalendarEvent({
    required this.title,
    required this.start,
    required this.end,
    required this.isAllDay,
    required this.sourceEventKey,
    required this.isRecurring,
    required this.attendeeCount,
    required this.isPriorityLinked,
    required this.icon,
    required this.color,
    required this.event,
  });

  final String title;
  final DateTime start;
  final DateTime end;
  final bool isAllDay;
  final String sourceEventKey;
  final bool isRecurring;
  final int attendeeCount;
  final bool isPriorityLinked;
  final IconData icon;
  final Color color;

  /// The calendar event, Google's or Outlook's.
  final gcal.Event event;

  /// A Google or Outlook event; null when cancelled or without times.
  static _CalendarEvent? fromGoogle(gcal.Event event) {
    if (event.status == 'cancelled') return null;
    final start =
        event.start?.dateTime?.toLocal() ?? event.start?.date?.toLocal();
    final end = event.end?.dateTime?.toLocal() ?? event.end?.date?.toLocal();
    if (start == null || end == null) return null;
    return _CalendarEvent(
      title: event.summary?.trim().isNotEmpty == true
          ? event.summary!.trim()
          : 'Untitled event',
      start: start,
      end: end,
      isAllDay: event.start?.dateTime == null,
      sourceEventKey: event.id == null
          ? 'google:${event.iCalUID ?? '${event.summary}:$start'}'
          : CalendarService.eventKey(event),
      isRecurring:
          event.recurringEventId != null ||
          event.recurrence?.isNotEmpty == true,
      attendeeCount: event.attendees?.length ?? 0,
      isPriorityLinked:
          event.extendedProperties?.private?['vivordoPriority'] == 'true',
      icon: CupertinoIcons.calendar,
      color: CalendarService.isOutlook(event)
          ? MyDayScreen.purple
          : const Color(0xFF3978F6),
      event: event,
    );
  }

  String get timeLabel =>
      isAllDay ? 'All day' : DateFormat('h:mm a').format(start);

  String get durationLabel {
    if (isAllDay) return 'All-day event';
    final minutes = end.difference(start).inMinutes;
    if (minutes < 60) return '$minutes min';
    final hours = minutes ~/ 60;
    final remainder = minutes % 60;
    return remainder == 0 ? '${hours}h' : '${hours}h ${remainder}m';
  }
}
