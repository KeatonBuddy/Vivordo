import 'dart:async';
import '../widgets/numeric_text.dart';
import '../widgets/visible_stream_builder.dart';
import '../widgets/contextual_insight_bar.dart';
import '../widgets/duo_layout.dart';
import '../src/services/active_workout_navigation.dart';
import '../widgets/workout_rest_timer.dart';
import '../widgets/training_load_card.dart';
import '../src/utils/training_load_view.dart';
import '../widgets/ios_pull_down_menu.dart';
import '../widgets/apple_ui.dart';
import '../widgets/vivordo_time_picker.dart';
import 'package:flutter/cupertino.dart'
    show
        CupertinoButton,
        CupertinoIcons,
        CupertinoSwitch,
        CupertinoActivityIndicator;
import '../src/services/notification_service.dart';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:intl/intl.dart';

import '../src/services/activity_goals_service.dart';
import '../src/services/active_workout_storage.dart';
import '../src/services/health_service.dart';
import '../src/services/recent_activity_service.dart';
import '../src/services/exercise_catalog_service.dart';
import '../src/services/workout_service.dart';
import '../src/utils/custom_exercise_backfill.dart';
import '../src/utils/exercise_picker_results.dart';
import '../src/services/personal_profile_service.dart';
import '../src/services/workout_live_activity_service.dart';
import '../src/utils/workout_activity_visual.dart';
import '../src/utils/day_key.dart';
import '../src/utils/home_metrics_summary.dart' show durationUntilNextLocalDay;
import '../src/utils/activity_source.dart';
import '../src/utils/fitness_goal_insight.dart';
import '../src/services/metrics_repository.dart';
import 'exercise_detail_screen.dart';
import 'personal_profile_screen.dart';
import 'profile_screen.dart' show SettingsScreen;
import 'workout_summary_screen.dart';

const _purple = Color(0xFF6B5CE7);
const _muted = Color(0xFF85859B);

/// One colour per option group, in the catalog's group order, so Position
/// chips always look alike. Options a person added use _muted.
const _optionGroupColors = [
  Color(0xFF2F80ED), // Position
  Color(0xFFE2557B), // Arms & legs
  Color(0xFF16A37F), // Grip width
  Color(0xFFD9822B), // Grip
  _purple, // Equipment
  Color(0xFF0FA3B1), // Angle
  Color(0xFFB0539C), // Stance
];

/// Shared in-memory workout timer state for navigation affordances.
class FitnessWorkoutTimerState {
  const FitnessWorkoutTimerState._();

  static final ValueNotifier<bool> isRunning = ValueNotifier<bool>(false);

  static Future<void> restore() async {
    final stored = await ActiveWorkoutStorage.read();
    isRunning.value = stored != null;
    if (stored == null) {
      await WorkoutLiveActivityService.end();
      return;
    }
    final startedAt = DateTime.tryParse(stored['startedAt'] as String? ?? '');
    if (startedAt == null) return;
    final exercises = stored['exercises'];
    final exerciseList = exercises is List ? exercises : const [];
    final first = exerciseList.isEmpty ? null : exerciseList.first;
    final title = first is Map
        ? (first['name'] as String? ?? 'Workout')
        : 'Workout';
    await WorkoutLiveActivityService.start(
      startedAt: startedAt.toLocal(),
      title: title,
      exerciseCount: exerciseList.length,
    );
  }

  static void start({
    DateTime? startedAt,
    String title = 'Workout',
    int exerciseCount = 0,
  }) {
    isRunning.value = true;
    if (startedAt != null) {
      unawaited(
        WorkoutLiveActivityService.start(
          startedAt: startedAt,
          title: title,
          exerciseCount: exerciseCount,
        ),
      );
    }
  }

  static void update({required String title, required int exerciseCount}) {
    if (!isRunning.value) return;
    unawaited(
      WorkoutLiveActivityService.update(
        title: title,
        exerciseCount: exerciseCount,
      ),
    );
  }

  static void stop() {
    isRunning.value = false;
    unawaited(WorkoutLiveActivityService.end());
  }
}

class FitnessScreen extends StatefulWidget {
  const FitnessScreen({
    super.key,
    this.isActive = true,
    this.actionsKey,
    this.ringsKey,
    this.buttonsKey,
    this.weekKey,
    this.recentKey,
    this.bodyKey,
  });

  final bool isActive;

  /// Spotlight targets for the Fitness tour.
  final Key? actionsKey;
  final Key? ringsKey;
  final Key? buttonsKey;
  final Key? weekKey;
  final Key? recentKey;
  final Key? bodyKey;

  @override
  State<FitnessScreen> createState() => _FitnessScreenState();
}

class _FitnessScreenState extends State<FitnessScreen> {
  bool _deferredInitializationStarted = false;
  bool _deferredInitializationScheduled = false;
  Timer? _deferredInitializationTimer;
  final Map<String, int> _strengthGoals = Map.of(kDefaultStrengthGoals);

  /// The last 30 full days, read by the body card for the latest heart scan
  /// and synced weight/body fat. Created once so rebuilds of this screen
  /// don't reopen the Firestore listener.
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _recentDays;

  @override
  void initState() {
    super.initState();
    final user = FirebaseAuth.instance.currentUser;
    _recentDays = user == null
        ? const Stream.empty()
        : FirebaseFirestore.instance
              .collection('users')
              .doc(user.uid)
              .collection('metrics_daily')
              .orderBy(FieldPath.documentId, descending: true)
              .limit(30)
              .snapshots();
    _startDeferredInitializationIfActive();
  }

  @override
  void didUpdateWidget(covariant FitnessScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      _deferredInitializationTimer?.cancel();
      _deferredInitializationTimer = null;
      _deferredInitializationScheduled = false;
    }
    if (!oldWidget.isActive && widget.isActive) {
      _startDeferredInitializationIfActive();
    }
  }

  void _startDeferredInitializationIfActive() {
    if (!widget.isActive ||
        _deferredInitializationStarted ||
        _deferredInitializationScheduled) {
      return;
    }
    _deferredInitializationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive) {
        _deferredInitializationScheduled = false;
        return;
      }
      _deferredInitializationTimer = Timer(
        const Duration(milliseconds: 220),
        () {
          _deferredInitializationTimer = null;
          _deferredInitializationScheduled = false;
          if (!mounted || !widget.isActive || _deferredInitializationStarted) {
            return;
          }
          _deferredInitializationStarted = true;
          unawaited(_restoreActiveWorkout());
          unawaited(_backfillLegacyExerciseMinutes());
          unawaited(_backfillPersonalBests());
          unawaited(_loadStrengthGoals());
        },
      );
    });
  }

  @override
  void dispose() {
    _deferredInitializationTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadStrengthGoals() async {
    try {
      final goals = await ActivityGoalsService.loadStrengthGoals();
      if (!mounted) return;
      setState(() {
        _strengthGoals
          ..clear()
          ..addAll(goals);
      });
    } catch (error) {
      debugPrint('FitnessScreen: failed to load strength goals: $error');
    }
  }

  Future<void> _backfillLegacyExerciseMinutes() async {
    try {
      final migrated = await WorkoutService.migrateLegacyExerciseMinutesOnce();
      if (migrated > 0) {
        debugPrint(
          'WorkoutService: added $migrated legacy workout(s) to exercise time.',
        );
      }
    } catch (error) {
      debugPrint(
        'WorkoutService: legacy exercise-time backfill failed: $error',
      );
    }
  }

  Future<void> _backfillPersonalBests() async {
    try {
      final updated = await WorkoutService.backfillPersonalBestsOnce();
      if (updated > 0) {
        debugPrint(
          'WorkoutService: checked $updated workout(s) for personal bests.',
        );
      }
    } catch (error) {
      debugPrint('WorkoutService: personal-best backfill failed: $error');
    }
  }

  Future<void> _restoreActiveWorkout() async {
    if (_activeWorkoutDraft != null) return;
    final restored = await _ActiveWorkoutDraft.restore();
    if (restored == null) return;
    _activeWorkoutDraft = restored;
    FitnessWorkoutTimerState.start(
      startedAt: restored.startedAt,
      title: restored.liveActivityTitle,
      exerciseCount: restored.exercises.length,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return Scaffold(
      backgroundColor: colors.page,
      body: CollapsingTitle(
        title: 'Fitness',
        threshold: 48,
        child: SafeArea(
          // With the iPhone Duo's side rail nothing covers the bottom edge, so the
          // page runs under it like a native list instead of stopping short of it.
          bottom: !DuoPose.of(context).trailingTabBar,
          child: _buildPage(
            today: [
              // At large text the actions go under the title, so the
              // title keeps the width.
              Builder(
                builder: (context) {
                  final title = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Fitness',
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
                  );
                  final actions = Row(
                    key: widget.actionsKey,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: _WorkoutStreakPill(),
                      ),
                      IconButton(
                        onPressed: _openGoals,
                        tooltip: 'Goals',
                        icon: const Icon(CupertinoIcons.scope, color: _purple),
                      ),
                    ],
                  );
                  return MediaQuery.textScalerOf(context).scale(34) > 46
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [title, actions],
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: title),
                            actions,
                          ],
                        );
                },
              ),
              const SizedBox(height: 18),
              KeyedSubtree(
                key: widget.ringsKey,
                child: _TodayActivityRings(onTap: _openMonthlyRings),
              ),
              const SizedBox(height: 12),
              ValueListenableBuilder<bool>(
                key: widget.buttonsKey,
                valueListenable: FitnessWorkoutTimerState.isRunning,
                builder: (context, isWorkoutRunning, _) => Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 52,
                        child: FilledButton.icon(
                          onPressed: _startWorkout,
                          icon: Icon(
                            isWorkoutRunning && _activeWorkoutDraft != null
                                ? CupertinoIcons.timer
                                : Icons.fitness_center_rounded,
                          ),
                          label: _WorkoutButtonLabel(
                            draft: isWorkoutRunning
                                ? _activeWorkoutDraft
                                : null,
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: _purple,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      height: 52,
                      child: OutlinedButton.icon(
                        onPressed: _logActivity,
                        icon: const Icon(CupertinoIcons.add),
                        label: const Text(
                          'Log activity',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _purple,
                          side: BorderSide(
                            color: _purple.withValues(alpha: .45),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const _SuggestRoutineRow(),
            ],
            week: [
              const SizedBox(height: 24),
              KeyedSubtree(
                key: widget.weekKey,
                child: _ThisWeekCard(strengthGoals: _strengthGoals),
              ),
              const _TrainingLoadSection(),
            ],
            rest: [
              const SizedBox(height: 24),
              KeyedSubtree(key: widget.recentKey, child: const _RecentFeed()),
              const SizedBox(height: 24),
              KeyedSubtree(key: widget.bodyKey, child: _BodyCard(_recentDays)),
            ],
          ),
        ),
      ),
    );
  }

  final _detail = ValueNotifier<Widget?>(null);

  /// One scrolling column on a phone. On an unfolded iPhone Duo today's
  /// activity, the buttons, Recent and Body keep the right pane, where the
  /// closed phone had them; the week takes the left, and a recent workout
  /// opens over it.
  Widget _buildPage({
    required List<Widget> today,
    required List<Widget> week,
    required List<Widget> rest,
  }) {
    Widget scroll(List<Widget> children, {double right = 18}) =>
        SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(18, 22, right, 150),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          ),
        );
    if (!DuoPose.of(context).twoPane) {
      return scroll([...today, ...week, ...rest]);
    }
    return DuoDetail(
      detail: _detail,
      child: DuoPanes(
        cover: scroll([...today, ...rest]),
        extra: DuoDetail.pane(
          _detail,
          ColoredBox(
            color: context.vivordoColors.page,
            // The week opens with the gap from the section above it.
            child: scroll(week.skip(1).toList(), right: 0),
          ),
        ),
      ),
    );
  }

  Future<void> _logActivity() async {
    // The sheet shows its own saved / will-sync toast before closing.
    await showAppleSheet<bool>(
      context,
      builder: (_) => const _LogActivityDialog(),
    );
  }

  Future<void> _startWorkout() async {
    if (ActiveWorkoutNavigation.focusExisting()) return;
    _activeWorkoutDraft ??= await _ActiveWorkoutDraft.restore();
    _activeWorkoutDraft ??= await _ActiveWorkoutDraft.fresh();
    await _activeWorkoutDraft!.persist();
    if (!mounted) return;
    final draft = _activeWorkoutDraft!;
    FitnessWorkoutTimerState.start(
      startedAt: draft.startedAt,
      title: draft.liveActivityTitle,
      exerciseCount: draft.exercises.length,
    );
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const ActiveWorkoutScreen()));
    if (mounted) setState(() {});
  }

  Future<void> _openGoals() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FitnessGoalsScreen(strengthGoals: _strengthGoals),
      ),
    );
    if (mounted) setState(() {});
  }

  void _openMonthlyRings() {
    if (!DuoPose.of(context).twoPane) {
      showAppleSheet<void>(context, builder: (_) => const MonthlyRingsSheet());
      return;
    }
    // Unfolded, it takes the pane across the hinge; Done returns the week.
    _detail.value = Material(
      color: context.vivordoColors.page,
      child: const Align(
        alignment: Alignment.topCenter,
        child: MonthlyRingsSheet(),
      ),
    );
  }
}

class _TodayActivityRings extends StatefulWidget {
  const _TodayActivityRings({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_TodayActivityRings> createState() => _TodayActivityRingsState();
}

class _TodayActivityRingsState extends State<_TodayActivityRings>
    with WidgetsBindingObserver {
  StreamSubscription<User?>? _authSubscription;
  Timer? _midnightTimer;
  String? _uid;
  late DateTime _day;
  late String _dayKey;
  late Stream<MetricWindow> _historyStream;
  late Stream<ActivityGoals> _goalsStream;
  Object? _insightKey;
  String _insight = '';
  bool _active = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _connect();
    _authSubscription = FirebaseAuth.instance.authStateChanges().listen((_) {
      if (mounted) _refreshIfStale();
    });
  }

  void _connect() {
    _uid = FirebaseAuth.instance.currentUser?.uid;
    final now = DateTime.now();
    _day = DateTime(now.year, now.month, now.day);
    _dayKey = DateFormat('yyyy-MM-dd').format(_day);
    _insightKey = null;
    var goalsHadError = false;
    _historyStream = _uid == null
        ? Stream.multi((controller) {
            controller.add(const MetricWindow(days: {}));
            controller.close();
          })
        : MetricsRepository.instance.watchActivity(
            uid: _uid!,
            endDay: _dayKey,
            startDay: DateFormat(
              'yyyy-MM-dd',
            ).format(DateTime(now.year, now.month, now.day - 14)),
          );
    _goalsStream = ActivityGoalsService.watch()
        .handleError((Object error, StackTrace stack) {
          goalsHadError = true;
          Error.throwWithStackTrace(error, stack);
        })
        .distinct((a, b) {
          final recovering = goalsHadError;
          goalsHadError = false;
          return !recovering &&
              a.steps == b.steps &&
              a.activeCalories == b.activeCalories &&
              a.exerciseMinutes == b.exerciseMinutes;
        });
  }

  void _refreshIfStale() {
    if (_uid != FirebaseAuth.instance.currentUser?.uid ||
        _dayKey != DateFormat('yyyy-MM-dd').format(DateTime.now())) {
      setState(_connect);
    }
    _scheduleMidnight();
  }

  void _scheduleMidnight() {
    _midnightTimer?.cancel();
    if (!_active) return;
    final now = DateTime.now();
    _midnightTimer = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      _refreshIfStale,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _active = TickerMode.valuesOf(context).enabled;
    _refreshIfStale();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshIfStale();
  }

  @override
  void dispose() {
    _midnightTimer?.cancel();
    _authSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return VisibleStreamBuilder<MetricWindow>(
      key: ValueKey((_uid, _dayKey)),
      stream: _historyStream,
      builder: (context, snapshot) {
        final history =
            snapshot.data?.days ?? const <String, Map<String, dynamic>>{};
        final data = history[_dayKey];
        final steps = ((data?['steps'] as Map?)?['sum'] as num?)?.round() ?? 0;
        final calories =
            ((data?['active_calories'] as Map?)?['sum'] as num?)?.round() ?? 0;
        final exercise =
            ((data?['exercise_time'] as Map?)?['sum'] as num?)?.round() ?? 0;

        return VisibleStreamBuilder<ActivityGoals>(
          stream: _goalsStream,
          initialData: const ActivityGoals(),
          builder: (context, goalsSnapshot) {
            final goals = goalsSnapshot.data ?? const ActivityGoals();
            final insightKey = (
              history,
              goals.steps,
              goals.activeCalories,
              goals.exerciseMinutes,
              _dayKey,
            );
            if (_insightKey != insightKey) {
              _insightKey = insightKey;
              _insight = fitnessGoalInsight(
                data,
                goals,
                history: history,
                now: _day,
              );
            }
            final number = NumberFormat.decimalPattern();
            final rings = [
              (steps, goals.steps, 'steps'),
              (calories, goals.activeCalories, 'kcal'),
              (exercise, goals.exerciseMinutes, 'min'),
            ];
            final progress = [
              for (final ring in rings)
                ring.$2 <= 0 ? 1.0 : (ring.$1 / ring.$2).clamp(0.0, 1.0),
            ];
            final open = [
              for (var i = 0; i < rings.length; i++)
                if (progress[i] < 1) i,
            ]..sort((a, b) => progress[b].compareTo(progress[a]));
            final next = open.isEmpty ? null : rings[open.first];
            // Nothing supplying activity in the loaded window: a way to
            // connect, not empty rings that look like a still day.
            final noSource =
                snapshot.hasData && !hasActivityData(history.values);
            return Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: Ink(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: const Color(0xFFAA91FF).withValues(alpha: .6),
                  ),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF5844ED), Color(0xFF3529AD)],
                  ),
                ),
                child: InkWell(
                  onTap: noSource
                      ? () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const SettingsScreen(),
                          ),
                        )
                      : widget.onTap,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 14, 12),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            SizedBox(
                              width: 68,
                              height: 68,
                              child: Semantics(
                                label:
                                    'Activity rings: '
                                    'steps ${(progress[0] * 100).round()}%, '
                                    'calories ${(progress[1] * 100).round()}%, '
                                    'exercise ${(progress[2] * 100).round()}%',
                                child: ExcludeSemantics(
                                  // On unfold the rings sweep round to
                                  // today's values.
                                  child: DuoUnfoldIn.custom(
                                    builder: (context, t) => CustomPaint(
                                      painter: ActivityRingsPainter(
                                        move: progress[0] * t,
                                        exercise: progress[1] * t,
                                        stand: progress[2] * t,
                                        moveColor: Colors.white,
                                        trackColor: Colors.white.withValues(
                                          alpha: .18,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Today\'s activity',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFFE8E0FF),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    noSource
                                        ? 'Connect Apple Health'
                                        : '${3 - open.length} of 3 closed',
                                    style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    noSource
                                        ? 'To track your steps, calories and exercise'
                                        : next == null
                                        ? 'Every goal reached today.'
                                        : '${number.format(next.$2 - next.$1)} ${next.$3} to your next ring',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Color(0xFFF1ECFF),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(
                              CupertinoIcons.chevron_right,
                              color: Color(0xFFE8E0FF),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Container(
                          height: 1,
                          color: Colors.white.withValues(alpha: .15),
                        ),
                        const SizedBox(height: 9),
                        // Three numbers in a row: grows only so far, so they
                        // stay the same size side by side.
                        MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.3,
                          child: IntrinsicHeight(
                            child: Row(
                              children: [
                                for (var i = 0; i < rings.length; i++) ...[
                                  if (i > 0)
                                    VerticalDivider(
                                      width: 1,
                                      color: Colors.white.withValues(
                                        alpha: .15,
                                      ),
                                    ),
                                  Expanded(
                                    child: _HeroStat(
                                      color: i == 0
                                          ? Colors.white
                                          : ActivityRingsPainter.ringColors[i],
                                      value: noSource
                                          ? '—'
                                          : number.format(rings[i].$1),
                                      detail:
                                          '/ ${number.format(rings[i].$2)} ${rings[i].$3}',
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ).withScreenInsight(
              ScreenInsight(
                'fitness',
                'Your activity',
                snapshot.hasError ||
                        snapshot.data?.error != null ||
                        goalsSnapshot.hasError
                    ? 'Your activity or goals could not be loaded. Refresh before comparing progress.'
                    : !snapshot.hasData ||
                          goalsSnapshot.connectionState ==
                              ConnectionState.waiting
                    ? 'Loading your activity and saved goals…'
                    : _insight,
              ),
            );
          },
        );
      },
    );
  }
}

class _WorkoutStreakPill extends StatefulWidget {
  const _WorkoutStreakPill();

  @override
  State<_WorkoutStreakPill> createState() => _WorkoutStreakPillState();
}

class _WorkoutStreakPillState extends State<_WorkoutStreakPill> {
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
          // Nothing to show off yet.
          if (streak == 0) return const SizedBox.shrink();
          return _PillButton(
            icon: CupertinoIcons.flame_fill,
            label: '$streak-day streak',
            color: Colors.orange,
          );
        },
      );
}

class _ProfileMetric extends StatelessWidget {
  const _ProfileMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text(
        label,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: _muted,
        ),
      ),
      const SizedBox(height: 7),
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          value,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
        ),
      ),
    ],
  );
}

class _ProfileDivider extends StatelessWidget {
  const _ProfileDivider();

  @override
  Widget build(BuildContext context) =>
      Container(width: 1, height: 40, color: context.vivordoColors.border);
}

class _HeroStat extends StatelessWidget {
  const _HeroStat({
    required this.color,
    required this.value,
    required this.detail,
  });

  final Color color;
  final String value, detail;

  // One line: the dot, the value and its goal ("● 0 / 10,000 steps"),
  // kept clear of the dividers between the three.
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: _line(),
  );

  Widget _line() => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Flexible(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              NumericText(
                value,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              Text(
                ' $detail',
                style: const TextStyle(fontSize: 11, color: Color(0xFFE8E0FF)),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, {this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 36,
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
        ?trailing,
      ],
    ),
  );
}

class _SectionNote extends StatelessWidget {
  const _SectionNote(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(fontSize: 12, color: context.vivordoColors.textSecondary),
  );
}

class _ThisWeekCard extends StatefulWidget {
  const _ThisWeekCard({required this.strengthGoals});

  final Map<String, int> strengthGoals;

  @override
  State<_ThisWeekCard> createState() => _ThisWeekCardState();
}

class _ThisWeekCardState extends State<_ThisWeekCard> {
  // ponytail: the week is fixed when the screen first builds; a screen left
  // open across Sunday midnight shows last week until it is rebuilt.
  late final DateTime _monday;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _metrics;
  late final Stream<List<SavedWorkout>> _workouts;

  @override
  void initState() {
    super.initState();
    final today = DateUtils.dateOnly(DateTime.now());
    _monday = today.subtract(Duration(days: today.weekday - 1));
    final user = FirebaseAuth.instance.currentUser;
    _metrics = user == null
        ? const Stream.empty()
        : FirebaseFirestore.instance
              .collection('users')
              .doc(user.uid)
              .collection('metrics_daily')
              .where(
                FieldPath.documentId,
                isGreaterThanOrEqualTo: localDayKey(_monday),
              )
              .where(
                FieldPath.documentId,
                isLessThanOrEqualTo: localDayKey(
                  _monday.add(const Duration(days: 6)),
                ),
              )
              .orderBy(FieldPath.documentId)
              .snapshots();
    _workouts = WorkoutService.watchBetween(
      start: _monday,
      end: _monday.add(const Duration(days: 7)),
    );
  }

  static double _sum(Map<String, dynamic>? data, String key) =>
      ((data?[key] as Map?)?['sum'] as num?)?.toDouble() ?? 0;

  @override
  Widget build(
    BuildContext context,
  ) => VisibleStreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
    stream: _metrics,
    builder: (context, metricsSnapshot) => VisibleStreamBuilder<List<SavedWorkout>>(
      stream: _workouts,
      builder: (context, workoutsSnapshot) {
        final colors = context.vivordoColors;
        final today = DateUtils.dateOnly(DateTime.now());
        final byDay = {
          for (final doc
              in metricsSnapshot.data?.docs ??
                  const <QueryDocumentSnapshot<Map<String, dynamic>>>[])
            doc.id: doc.data(),
        };
        final workouts = workoutsSnapshot.data ?? const <SavedWorkout>[];
        final workoutDays = {
          for (final workout in workouts)
            DateUtils.dateOnly(workout.completedAt.toLocal()),
        };
        final days = List.generate(7, (index) {
          final date = _monday.add(Duration(days: index));
          final data = byDay[localDayKey(date)];
          return (
            date: date,
            minutes: _sum(data, 'exercise_time'),
            km: _sum(data, 'distance'),
            calories: _sum(data, 'active_calories'),
            workout: workoutDays.contains(date),
          );
        });
        final minutes = days.fold<double>(0, (t, d) => t + d.minutes);
        final km = days.fold<double>(0, (t, d) => t + d.km);
        final calories = days.fold<double>(0, (t, d) => t + d.calories);
        final maxMinutes = days.fold<double>(
          0,
          (m, d) => math.max(m, d.minutes),
        );
        final activeDays = days
            .where(
              (d) => d.workout || d.minutes > 0 || d.km > 0 || d.calories > 0,
            )
            .length;

        final setsByCategory = {
          for (final category in widget.strengthGoals.keys) category: 0,
        };
        for (final workout in workouts) {
          for (final exercise in workout.exercises) {
            final category = exercise.category.trim().toLowerCase();
            for (final key in setsByCategory.keys) {
              if (key.toLowerCase() == category) {
                setsByCategory[key] =
                    setsByCategory[key]! + exercise.sets.length;
              }
            }
          }
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SectionHeader(
              'This week',
              trailing: _SectionNote(
                '${workouts.length} ${workouts.length == 1 ? 'workout' : 'workouts'} · '
                '$activeDays active ${activeDays == 1 ? 'day' : 'days'}',
              ),
            ),
            const SizedBox(height: 6),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ExerciseDetailScreen()),
              ),
              child: _Card(
                child: Column(
                  children: [
                    // A chart: its day letters grow only as far as the
                    // other chart labels do (chartTextScaler).
                    MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.35,
                      child: SizedBox(
                        height: 96,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            for (final (index, day) in days.indexed)
                              _WeekDayBar(
                                order: .5 + .5 * index / days.length,
                                letter: 'MTWTFSS'[day.date.weekday - 1],
                                fraction: maxMinutes == 0
                                    ? 0
                                    : day.minutes / maxMinutes,
                                isToday: day.date == today,
                                workout: day.workout,
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: _ActivityStat(
                            value: '${minutes.round()} min',
                            label: 'Active',
                          ),
                        ),
                        Expanded(
                          child: _ActivityStat(
                            value: _units(context).formatDistance(km),
                            label: 'Distance',
                          ),
                        ),
                        Expanded(
                          child: _ActivityStat(
                            value:
                                '${NumberFormat.decimalPattern().format(calories.round())} kcal',
                            label: 'Burned',
                          ),
                        ),
                      ],
                    ),
                    if (setsByCategory.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Divider(height: 1, color: colors.border),
                      const SizedBox(height: 14),
                      for (final entry in setsByCategory.entries) ...[
                        _StrengthRow(
                          label: entry.key,
                          value: entry.value,
                          goal: widget.strengthGoals[entry.key]!,
                        ),
                        if (entry.key != setsByCategory.keys.last)
                          const SizedBox(height: 11),
                      ],
                    ],
                    if (workoutsSnapshot.hasError ||
                        metricsSnapshot.hasError) ...[
                      const SizedBox(height: 10),
                      const Text(
                        'Some of this week’s activity could not be loaded.',
                        style: TextStyle(fontSize: 12, color: Colors.redAccent),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// This week against the usual one; hidden while it's still learning.
/// Opens Vivordo AI to build a routine and save it to the user's workouts;
/// hidden where there's no chat (e.g. in tests).
class _SuggestRoutineRow extends StatelessWidget {
  const _SuggestRoutineRow();

  @override
  Widget build(BuildContext context) {
    final ask = vivordoAiAsker(context);
    if (ask == null) return const SizedBox.shrink();
    final colors = context.vivordoColors;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Material(
        color: colors.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: _purple.withValues(alpha: .35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => ask(
            const ScreenInsight(
              'workout_routine',
              'Workout routine',
              'I can build a routine and save it to your workouts. What\'s '
                  'the goal, and what equipment do you have?',
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: _purple.withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    CupertinoIcons.sparkles,
                    color: _purple,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Suggest a routine',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colors.textPrimary,
                        ),
                      ),
                      Text(
                        'Vivordo AI builds one for your goal',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(CupertinoIcons.chevron_right, color: colors.textSecondary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TrainingLoadSection extends StatefulWidget {
  const _TrainingLoadSection();

  @override
  State<_TrainingLoadSection> createState() => _TrainingLoadSectionState();
}

class _TrainingLoadSectionState extends State<_TrainingLoadSection> {
  late final _load = watchTrainingLoadRecord(DateTime.now());

  @override
  Widget build(BuildContext context) =>
      VisibleStreamBuilder<({TrainingLoadView? view, int? learningDaysToGo})?>(
        stream: _load,
        builder: (context, snapshot) {
          final view = snapshot.data?.view;
          final daysToGo = snapshot.data?.learningDaysToGo;
          if (view == null && daysToGo == null) {
            return const SizedBox.shrink();
          }
          final colors = context.vivordoColors;
          return Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _SectionHeader('Training load'),
                const SizedBox(height: 6),
                if (view != null)
                  TrainingLoadCard(
                    view: view,
                    onTap: () => showTrainingLoadDetails(context, view),
                  )
                else
                  // Still building a usual week to compare with.
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colors.card,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: colors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Learning your usual week',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'About $daysToGo ${daysToGo == 1 ? 'day' : 'days'} '
                          'to go. Then each week is compared with the ones '
                          'before it.',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 13,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      );
}

class _WeekDayBar extends StatelessWidget {
  const _WeekDayBar({
    required this.order,
    required this.letter,
    required this.fraction,
    required this.isToday,
    required this.workout,
  });

  /// Its turn when the bars rise on unfold: 0 first, 1 last.
  final double order;
  final String letter;
  final double fraction;
  final bool isToday, workout;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [
      DuoUnfoldIn.rise(
        order: order,
        child: Container(
          width: 16,
          height: math.max(4, fraction * 60),
          decoration: BoxDecoration(
            color: fraction == 0
                ? context.vivordoColors.input
                : _purple.withValues(alpha: isToday ? 1 : .55),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Text(
        letter,
        style: TextStyle(
          fontSize: 11,
          color: isToday ? _purple : _muted,
          fontWeight: isToday ? FontWeight.w800 : null,
        ),
      ),
      const SizedBox(height: 3),
      Container(
        width: 5,
        height: 5,
        decoration: BoxDecoration(
          color: workout ? _purple : Colors.transparent,
          shape: BoxShape.circle,
        ),
      ),
    ],
  );
}

/// Shown on the screen underneath, since the caller is about to close.
void _showSavedOffline(BuildContext context, String what) => showToast(
  context,
  "$what saved. It'll sync when you're online.",
  kind: ToastKind.offline,
);

enum _RecentFilter {
  all('All'),
  workouts('Workouts'),
  logged('Logged');

  const _RecentFilter(this.label);
  final String label;
}

/// Tracked workouts and logged activities in one newest-first list. The
/// Fitness screen shows the latest three; "See all" opens the full list.
class _RecentFeed extends StatefulWidget {
  const _RecentFeed({this.full = false});

  final bool full;

  @override
  State<_RecentFeed> createState() => _RecentFeedState();
}

class _RecentFeedState extends State<_RecentFeed> {
  static const _previewCount = 3;
  // ponytail: "See all" lists the newest 200 logged activities; page the
  // query if anyone logs more than that.
  static const _fullActivityLimit = 200;

  var _filter = _RecentFilter.all;
  late final Stream<List<SavedWorkout>> _workouts = widget.full
      ? WorkoutService.watchAll()
      : WorkoutService.watchRecent(limit: _previewCount);
  late final Stream<List<RecentActivity>> _activities =
      RecentActivityService.watch(
        limit: widget.full ? _fullActivityLimit : _previewCount,
      );

  @override
  Widget build(BuildContext context) {
    final chips = AppSegmented<_RecentFilter>(
      segments: {
        for (final filter in _RecentFilter.values) filter: filter.label,
      },
      value: _filter,
      onChanged: (filter) => setState(() => _filter = filter),
    );

    final feed = VisibleStreamBuilder<List<SavedWorkout>>(
      stream: _workouts,
      builder: (context, workouts) =>
          VisibleStreamBuilder<List<RecentActivity>>(
            stream: _activities,
            builder: (context, activities) {
              if ((workouts.connectionState == ConnectionState.waiting &&
                      !workouts.hasData) ||
                  (activities.connectionState == ConnectionState.waiting &&
                      !activities.hasData)) {
                return const _Card(
                  child: Center(child: CupertinoActivityIndicator()),
                );
              }
              final entries = <({DateTime at, Widget row})>[
                if (_filter != _RecentFilter.logged)
                  for (final workout in workouts.data ?? const <SavedWorkout>[])
                    (
                      at: workout.completedAt,
                      row: _RecentWorkoutRow(workout: workout),
                    ),
                if (_filter != _RecentFilter.workouts)
                  for (final activity
                      in activities.data ?? const <RecentActivity>[])
                    (
                      at: activity.day,
                      row: _RecentActivityRow(activity: activity),
                    ),
              ]..sort((a, b) => b.at.compareTo(a.at));
              final rows = widget.full
                  ? entries
                  : entries.take(_previewCount).toList();
              final failed = workouts.hasError || activities.hasError;

              if (rows.isEmpty) {
                return _Card(
                  child: Center(
                    child: Text(
                      failed
                          ? 'Could not load your recent activity.'
                          : switch (_filter) {
                              _RecentFilter.all =>
                                'No workouts or activities yet.',
                              _RecentFilter.workouts =>
                                'No workouts completed yet.',
                              _RecentFilter.logged =>
                                'No activities logged yet.',
                            },
                      style: const TextStyle(color: _muted),
                    ),
                  ),
                );
              }
              if (widget.full) {
                return ListView.separated(
                  padding: const EdgeInsets.only(bottom: 40),
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, index) => _Card(child: rows[index].row),
                );
              }
              return _Card(
                child: Column(
                  children: [
                    for (var index = 0; index < rows.length; index++) ...[
                      rows[index].row,
                      if (index < rows.length - 1) const Divider(),
                    ],
                  ],
                ),
              );
            },
          ),
    );

    if (widget.full) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            chips,
            const SizedBox(height: 12),
            Expanded(child: feed),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionHeader(
          'Recent',
          trailing: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const _AllActivityScreen()),
            ),
            child: const Text('See all'),
          ),
        ),
        chips,
        const SizedBox(height: 8),
        feed,
      ],
    );
  }
}

class _AllActivityScreen extends StatelessWidget {
  const _AllActivityScreen();

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.vivordoColors.page,
    appBar: AppBar(
      backgroundColor: context.vivordoColors.page,
      elevation: 0,
      title: const Text(
        'All Activity',
        style: TextStyle(fontWeight: FontWeight.w800),
      ),
      centerTitle: true,
    ),
    body: const _RecentFeed(full: true),
  );
}

class _BodyCard extends StatefulWidget {
  const _BodyCard(this.recentDays);

  final Stream<QuerySnapshot<Map<String, dynamic>>> recentDays;

  @override
  State<_BodyCard> createState() => _BodyCardState();
}

class _BodyCardState extends State<_BodyCard> {
  late final Stream<PersonalProfile> _profile = PersonalProfileService.watch();

  static double? _latestMetric(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    String key,
  ) {
    for (final doc in docs) {
      final value = ((doc.data()[key] as Map?)?['avg'] as num?)?.toDouble();
      if (value != null) return value;
    }
    return null;
  }

  static String _number(double? value) {
    if (value == null) return '--';
    return value.toStringAsFixed(value % 1 == 0 ? 0 : 1);
  }

  static String _updatedLabel(DateTime? updatedAt) {
    if (updatedAt == null) return 'Add your measurements';
    final local = updatedAt.toLocal();
    if (DateUtils.isSameDay(local, DateTime.now())) return 'Updated today';
    return 'Updated ${DateFormat('MMM d').format(local)}';
  }

  @override
  Widget build(BuildContext context) => VisibleStreamBuilder<PersonalProfile>(
    stream: _profile,
    initialData: const PersonalProfile(),
    builder: (context, profileSnapshot) =>
        VisibleStreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: widget.recentDays,
          builder: (context, metricsSnapshot) {
            final profile = profileSnapshot.data ?? const PersonalProfile();
            final docs = metricsSnapshot.data?.docs ?? const [];
            final height = profile.heightCm;
            final weight = profile.weightKg ?? _latestMetric(docs, 'weight');
            final bodyFat =
                profile.bodyFatPercent ?? _latestMetric(docs, 'body_fat');
            final bmi = height != null && height > 0 && weight != null
                ? weight / math.pow(height / 100, 2)
                : null;
            final hasValues =
                height != null || weight != null || bodyFat != null;
            final updatedAt = !hasValues
                ? null
                : profile.updatedAt ??
                      (docs.isEmpty ? null : DateTime.tryParse(docs.first.id));

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SectionHeader(
                  'Body',
                  trailing: _SectionNote(_updatedLabel(updatedAt)),
                ),
                const SizedBox(height: 6),
                Material(
                  color: context.vivordoColors.card,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(color: context.vivordoColors.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    splashColor: _purple.withValues(alpha: .10),
                    highlightColor: _purple.withValues(alpha: .055),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const PersonalProfileScreen(),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 16,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _ProfileMetric(
                              label: 'Weight',
                              value: weight == null
                                  ? '--'
                                  : _units(context).formatBodyWeight(weight),
                            ),
                          ),
                          const _ProfileDivider(),
                          Expanded(
                            child: _ProfileMetric(
                              label: 'BMI',
                              value: _number(bmi),
                            ),
                          ),
                          const _ProfileDivider(),
                          Expanded(
                            child: _ProfileMetric(
                              label: 'Body fat',
                              value: bodyFat == null
                                  ? '--'
                                  : '${_number(bodyFat)}%',
                            ),
                          ),
                          const Icon(
                            CupertinoIcons.chevron_right,
                            color: _muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
  );
}

class _RecentWorkoutRow extends StatelessWidget {
  const _RecentWorkoutRow({required this.workout});

  final SavedWorkout workout;

  @override
  Widget build(BuildContext context) {
    final dateLabel = _recentDayLabel(workout.completedAt);
    final durationLabel = _durationLabel(workout.durationSeconds);
    final visual = workoutActivityVisual(
      workout.displayName,
      category: workout.displayCategory,
    );

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showSummary(context),
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: _IconBox(icon: visual.icon, color: visual.color),
          title: Text(
            workout.displayName,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Text(
            [
              dateLabel,
              durationLabel,
              if (workout.setCount > 0) '${workout.setCount} sets',
              if (workout.primaryCardioOrSportExercise?.distanceKm
                  case final km? when km > 0)
                _units(context).formatDistance(km),
            ].join(' · '),
          ),
          trailing: const Icon(CupertinoIcons.chevron_right, color: _muted),
        ),
      ),
    );
  }

  String _durationLabel(int seconds) {
    final minutes = seconds ~/ 60;
    final remainingSeconds = seconds % 60;
    if (minutes == 0) return '${remainingSeconds}s';
    if (remainingSeconds == 0) return '${minutes}m';
    return '${minutes}m ${remainingSeconds}s';
  }

  void _showSummary(BuildContext context) =>
      DuoDetail.open(context, WorkoutSummaryScreen(workout: workout));
}

String _recentDayLabel(DateTime date) {
  final today = DateUtils.dateOnly(DateTime.now());
  final day = DateUtils.dateOnly(date.toLocal());
  if (day == today) return 'Today';
  if (day == today.subtract(const Duration(days: 1))) return 'Yesterday';
  return DateFormat(
    day.year == today.year ? 'EEE, MMM d' : 'MMM d, y',
  ).format(day);
}

class _RecentActivityRow extends StatelessWidget {
  const _RecentActivityRow({required this.activity});

  final RecentActivity activity;

  @override
  Widget build(BuildContext context) {
    final details = <String>[
      '${_recentDayLabel(activity.day)} · ${activity.minutes} min',
    ];
    if (activity.km != null) {
      details.add(_units(context).formatDistance(activity.km!));
    }
    if (activity.sets != null) details.add('${activity.sets} sets');
    final hasSets = activity.sets != null;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: _IconBox(
        icon: hasSets
            ? Icons.fitness_center_rounded
            : Icons.directions_run_rounded,
        color: hasSets ? _purple : const Color(0xFF22B879),
      ),
      title: Text(
        activity.name,
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
      subtitle: Text(details.join(' · ')),
    );
  }
}

class _LogActivityDialog extends StatefulWidget {
  const _LogActivityDialog();

  @override
  State<_LogActivityDialog> createState() => _LogActivityDialogState();
}

class _LogActivityDialogState extends State<_LogActivityDialog> {
  final _name = TextEditingController();
  final _minutes = TextEditingController();
  final _km = TextEditingController();
  final _sets = TextEditingController();
  DateTime _day = DateUtils.dateOnly(DateTime.now());
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _minutes.dispose();
    _km.dispose();
    _sets.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text;
    final kmText = _km.text;
    final setsText = _sets.text;
    final minutes = int.tryParse(_minutes.text);
    final typed = kmText.trim().isEmpty ? null : double.tryParse(kmText);
    // Typed in Settings → Units, saved in km.
    final km = typed == null
        ? null
        : context.read<ThemeController>().units.distanceToKm(typed);
    final sets = setsText.trim().isEmpty ? null : int.tryParse(setsText);
    if (name.trim().isEmpty || minutes == null || minutes <= 0) {
      setState(() => _error = 'Enter a name and valid number of minutes.');
      return;
    }
    if ((kmText.trim().isNotEmpty && typed == null) ||
        (setsText.trim().isNotEmpty && sets == null)) {
      setState(() => _error = 'Enter valid numbers for distance and sets.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final synced = await RecentActivityService.add(
        name: name,
        minutes: minutes,
        day: _day,
        km: km,
        sets: sets,
      );
      if (!mounted) return;
      if (synced) {
        showToast(context, 'Activity saved.', kind: ToastKind.success);
      } else {
        _showSavedOffline(context, 'Activity');
      }
      Navigator.pop(context, true);
    } catch (error) {
      debugPrint('Could not save activity: $error');
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = "Couldn't save the activity. Try again.";
      });
    }
  }

  Future<void> _pickDay() async {
    final picked = await showVivordoDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _day = picked);
  }

  @override
  Widget build(BuildContext context) => AppleFormSheet(
    title: 'Log activity',
    doneLabel: 'Add',
    busy: _saving,
    onDone: _save,
    onCancel: () => Navigator.pop(context, false),
    children: [
      AppleFormGroup(
        footer: "Counts toward today's Exercise ring.",
        children: [
          AppleFormTextRow(
            label: 'Activity',
            controller: _name,
            placeholder: 'e.g. Tennis',
            autofocus: true,
            textCapitalization: TextCapitalization.words,
          ),
          AppleFormTextRow(
            label: 'Duration',
            controller: _minutes,
            placeholder: 'Minutes',
            keyboardType: TextInputType.number,
          ),
          AppleFormRow(
            label: 'Date',
            onTap: _pickDay,
            trailing: AppleValuePill(DateFormat('MMM d, y').format(_day)),
          ),
        ],
      ),
      AppleFormGroup(
        header: 'Optional',
        children: [
          AppleFormTextRow(
            label: 'Distance',
            controller: _km,
            placeholder: _units(context).distanceLabel,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
          AppleFormTextRow(
            label: 'Sets',
            controller: _sets,
            placeholder: 'Count',
            keyboardType: TextInputType.number,
          ),
        ],
      ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Text(
            _error!,
            style: const TextStyle(color: appleRed, fontSize: 13),
          ),
        ),
    ],
  );
}

class FitnessGoalsScreen extends StatefulWidget {
  final Map<String, int> strengthGoals;
  const FitnessGoalsScreen({super.key, required this.strengthGoals});
  @override
  State<FitnessGoalsScreen> createState() => _FitnessGoalsScreenState();
}

class _FitnessGoalsScreenState extends State<FitnessGoalsScreen> {
  final Map<String, int> activity = {
    'Steps': 10000,
    'Active Calories': 700,
    'Exercise': 40,
    'Workouts': 4,
  };

  @override
  void initState() {
    super.initState();
    _loadActivityGoals();
    _loadStrengthGoals();
  }

  Future<void> _loadActivityGoals() async {
    final goals = await ActivityGoalsService.load();
    if (!mounted) return;
    setState(() {
      activity['Steps'] = goals.steps;
      activity['Active Calories'] = goals.activeCalories;
      activity['Exercise'] = goals.exerciseMinutes;
      activity['Workouts'] = goals.workoutsPerWeek;
    });
  }

  Future<void> _loadStrengthGoals() async {
    final goals = await ActivityGoalsService.loadStrengthGoals();
    if (!mounted) return;
    setState(() {
      widget.strengthGoals
        ..clear()
        ..addAll(goals);
    });
  }

  Future<void> _saveActivityGoals() => ActivityGoalsService.save(
    ActivityGoals(
      steps: activity['Steps']!,
      activeCalories: activity['Active Calories']!,
      exerciseMinutes: activity['Exercise']!,
      workoutsPerWeek: activity['Workouts']!,
    ),
  );

  Future<void> _edit(Map<String, int> target, String key, String unit) async {
    final editingActivityGoal = identical(target, activity);
    final controller = TextEditingController(text: '${target[key]}');
    final value = await showAppleSheet<int>(
      context,
      builder: (sheetContext) => AppleFormSheet(
        title: '$key goal',
        doneLabel: 'Save',
        onDone: () =>
            Navigator.pop(sheetContext, int.tryParse(controller.text)),
        children: [
          AppleFormGroup(
            children: [
              AppleFormTextRow(
                label: '${unit[0].toUpperCase()}${unit.substring(1)}',
                controller: controller,
                autofocus: true,
                keyboardType: TextInputType.number,
              ),
            ],
          ),
        ],
      ),
    );
    // Not disposed: the sheet's field is still animating out.
    if (value == null || value <= 0) return;
    setState(() => target[key] = value);
    try {
      if (editingActivityGoal) {
        await _saveActivityGoals();
      } else {
        await ActivityGoalsService.saveStrengthGoals(widget.strengthGoals);
      }
    } catch (error) {
      debugPrint('Could not save goal: $error');
      if (!mounted) return;
      showToast(
        context,
        "Couldn't save the goal. Try again.",
        kind: ToastKind.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.vivordoColors.page,
    appBar: AppBar(
      backgroundColor: context.vivordoColors.page,
      elevation: 0,
      title: const Text(
        'Fitness Goals',
        style: TextStyle(fontWeight: FontWeight.w800),
      ),
      centerTitle: true,
    ),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF7667F4), Color(0xFF5845DF)],
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(CupertinoIcons.scope, color: Colors.white, size: 32),
              SizedBox(height: 12),
              Text(
                'Build consistency',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                ),
              ),
              SizedBox(height: 4),
              Text(
                'Set goals that fit your routine. You can adjust them anytime.',
                style: TextStyle(color: Color(0xFFE4DFFF)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        for (final item in activity.entries) ...[
          _GoalTile(
            label: item.key,
            value: item.value,
            unit: {
              'Steps': 'steps / day',
              'Active Calories': 'calories / day',
              'Exercise': 'minutes / day',
              'Workouts': 'sessions / week',
            }[item.key]!,
            onEdit: () => _edit(
              activity,
              item.key,
              item.key == 'Workouts' ? 'sessions' : 'daily',
            ),
          ),
          const SizedBox(height: 9),
        ],
        const Padding(
          padding: EdgeInsets.only(top: 12, bottom: 9),
          child: Text(
            'Weekly strength goals',
            style: TextStyle(
              fontSize: 13,
              color: _muted,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        for (final item in widget.strengthGoals.entries) ...[
          _GoalTile(
            label: item.key,
            value: item.value,
            unit: 'sets / week',
            onEdit: () => _edit(widget.strengthGoals, item.key, 'sets'),
          ),
          const SizedBox(height: 9),
        ],
      ],
    ),
  );
}

class ActiveWorkoutScreen extends StatefulWidget {
  const ActiveWorkoutScreen({super.key});
  @override
  State<ActiveWorkoutScreen> createState() => _ActiveWorkoutScreenState();
}

_ActiveWorkoutDraft? _activeWorkoutDraft;

/// Restores the persisted workout before a Live Activity deep link opens the
/// workout route. This prevents [ActiveWorkoutScreen] from creating a blank
/// draft while the app is launching from a terminated state.
Future<bool> prepareActiveWorkoutForLaunch({
  bool createIfMissing = false,
}) async {
  final restored =
      _activeWorkoutDraft ??
      await _ActiveWorkoutDraft.restore() ??
      (createIfMissing ? await _ActiveWorkoutDraft.fresh() : null);
  if (restored == null) return false;
  _activeWorkoutDraft = restored;
  if (createIfMissing) await restored.persist();
  FitnessWorkoutTimerState.start(
    startedAt: restored.startedAt,
    title: restored.liveActivityTitle,
    exerciseCount: restored.exercises.length,
  );
  return true;
}

class _WorkoutButtonLabel extends StatefulWidget {
  const _WorkoutButtonLabel({required this.draft});

  final _ActiveWorkoutDraft? draft;

  @override
  State<_WorkoutButtonLabel> createState() => _WorkoutButtonLabelState();
}

class _WorkoutButtonLabelState extends State<_WorkoutButtonLabel> {
  Timer? timer;
  bool _visible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    _updateTimer();
  }

  @override
  void didUpdateWidget(covariant _WorkoutButtonLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.draft != widget.draft) _updateTimer();
  }

  void _updateTimer() {
    timer?.cancel();
    timer = !_visible || widget.draft == null
        ? null
        : Timer.periodic(const Duration(seconds: 1), (_) {
            if (mounted) setState(() {});
          });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final draft = widget.draft;
    const style = TextStyle(fontWeight: FontWeight.w800);
    if (draft == null) return const Text('Start workout', style: style);
    final totalSeconds = DateTime.now().difference(draft.startedAt).inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = ((totalSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return Text(
      'Resume · ${hours > 0 ? '$hours:' : ''}$minutes:$seconds',
      style: style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    );
  }
}

class _ActiveWorkoutDraft {
  _ActiveWorkoutDraft({DateTime? startedAt, this.shareToCircle = false})
    : startedAt = startedAt ?? DateTime.now();

  final DateTime startedAt;
  final List<_WorkoutExercise> exercises = [];
  bool shareToCircle;

  String get liveActivityTitle =>
      exercises.isEmpty ? 'Workout' : exercises.first.name;

  Map<String, dynamic> toJson() => {
    'startedAt': startedAt.toUtc().toIso8601String(),
    'shareToCircle': shareToCircle,
    'exercises': exercises.map((exercise) => exercise.toJson()).toList(),
  };

  Future<void> persist() => ActiveWorkoutStorage.write(toJson());

  /// A new workout that starts with the user's last sharing choice.
  static Future<_ActiveWorkoutDraft> fresh() async => _ActiveWorkoutDraft(
    shareToCircle: await ActiveWorkoutStorage.readShareDefault(),
  );

  static Future<_ActiveWorkoutDraft?> restore() async {
    final json = await ActiveWorkoutStorage.read();
    if (json == null) return null;
    final startedAt = DateTime.tryParse(json['startedAt'] as String? ?? '');
    if (startedAt == null) {
      await ActiveWorkoutStorage.clear();
      return null;
    }
    final draft = _ActiveWorkoutDraft(
      startedAt: startedAt.toLocal(),
      shareToCircle: json['shareToCircle'] as bool? ?? false,
    );
    final savedExercises = json['exercises'];
    if (savedExercises is List) {
      draft.exercises.addAll(
        savedExercises.whereType<Map>().map(
          (value) =>
              _WorkoutExercise.fromJson(Map<String, dynamic>.from(value)),
        ),
      );
    }
    return draft;
  }
}

class _ActiveWorkoutScreenState extends State<ActiveWorkoutScreen> {
  Route<dynamic>? _registeredRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _registeredRoute = ModalRoute.of(context);
    ActiveWorkoutNavigation.register(context);
  }

  Timer? timer;
  late final _ActiveWorkoutDraft draft;
  bool saving = false;
  bool savingTemplate = false;
  bool refreshingDistance = false;
  double? trackedDistanceKm;
  final _distanceDisplay = ValueNotifier<({double? km, bool loading})>((
    km: null,
    loading: false,
  ));
  final _setCount = ValueNotifier<int>(0);

  void _updateSetCount() {
    // Cardio and sports exercises keep placeholder sets that are never shown
    // or saved, so only count sets on strength exercises.
    _setCount.value = exercises.fold<int>(
      0,
      (total, exercise) =>
          exercise.isDistanceExercise || exercise.isSportsExercise
          ? total
          : total +
                exercise.sets.length +
                exercise.sets.where((set) => set.partner != null).length,
    );
  }

  DateTime? lastDistanceRefresh;

  DateTime get startedAt => draft.startedAt;
  List<_WorkoutExercise> get exercises => draft.exercises;
  int get seconds => DateTime.now().difference(startedAt).inSeconds;

  Future<void> _toggleCircleSharing() async {
    setState(() => draft.shareToCircle = !draft.shareToCircle);
    await Future.wait([
      draft.persist(),
      ActiveWorkoutStorage.writeShareDefault(draft.shareToCircle),
    ]);
  }

  @override
  void initState() {
    super.initState();
    draft = _activeWorkoutDraft ??= _ActiveWorkoutDraft();
    _updateSetCount();
    FitnessWorkoutTimerState.start(
      startedAt: draft.startedAt,
      title: draft.liveActivityTitle,
      exerciseCount: draft.exercises.length,
    );
    // The elapsed clock ticks inside _WorkoutElapsedLabel so this timer only
    // drives the distance refresh, which is already gated to 15s intervals.
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_hasCardioExercise &&
          !refreshingDistance &&
          (lastDistanceRefresh == null ||
              DateTime.now().difference(lastDistanceRefresh!).inSeconds >=
                  15)) {
        unawaited(_refreshTrackedDistance());
      }
    });
    unawaited(draft.persist());
    unawaited(_restorePreviousSets());
    if (_hasCardioExercise) unawaited(_refreshTrackedDistance());
  }

  Future<void> _restorePreviousSets() async {
    final missing = {
      for (final exercise in exercises)
        if (!exercise.historyLoaded) exercise: exercise.name,
    };
    if (missing.isEmpty) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    try {
      final history = await WorkoutService.loadLatestExerciseSets(
        missing.values,
      );
      if (!mounted || FirebaseAuth.instance.currentUser?.uid != uid) return;
      setState(() {
        for (final MapEntry(key: exercise, value: name) in missing.entries) {
          // Switched to another variation meanwhile: its own reload follows.
          if (!exercises.contains(exercise) ||
              exercise.historyLoaded ||
              exercise.name != name) {
            continue;
          }
          exercise.applyHistory(history[name.trim().toLowerCase()] ?? []);
        }
      });
      await draft.persist();
    } catch (error) {
      debugPrint('Could not restore previous exercise sets: $error');
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    ActiveWorkoutNavigation.unregister(_registeredRoute);
    _distanceDisplay.dispose();
    _setCount.dispose();
    super.dispose();
  }

  bool get _hasCardioExercise =>
      exercises.any((exercise) => exercise.isDistanceExercise);

  Future<double?> _refreshTrackedDistance({bool force = false}) async {
    if (!_hasCardioExercise || refreshingDistance) return trackedDistanceKm;
    if (!force &&
        lastDistanceRefresh != null &&
        DateTime.now().difference(lastDistanceRefresh!).inSeconds < 15) {
      return trackedDistanceKm;
    }

    refreshingDistance = true;
    if (mounted) {
      _distanceDisplay.value = (km: trackedDistanceKm, loading: true);
    }
    try {
      final distance = await HealthService().readWalkingRunningDistanceKm(
        start: startedAt,
      );
      if (distance != null) trackedDistanceKm = distance;
    } finally {
      lastDistanceRefresh = DateTime.now();
      refreshingDistance = false;
      if (mounted) {
        _distanceDisplay.value = (km: trackedDistanceKm, loading: false);
      }
    }
    return trackedDistanceKm;
  }

  Future<void> _addExercises() async {
    final selected = await Navigator.of(context)
        .push<List<_ExerciseDefinition>>(
          MaterialPageRoute(
            builder: (_) => _AddExerciseScreen(
              initiallySelected: exercises
                  .map((exercise) => exercise.definition)
                  .toList(),
            ),
          ),
        );
    if (selected == null || selected.isEmpty || !mounted) return;
    await _applyExerciseSelection(selected, replaceCurrent: true);
  }

  Future<void> _applyExerciseSelection(
    List<_ExerciseDefinition> selected, {
    required bool replaceCurrent,
  }) async {
    final newDefinitions = selected
        .where(
          (definition) =>
              !exercises.any((exercise) => exercise.name == definition.name) &&
              definition.category != 'Cardio' &&
              definition.category != 'Sports',
        )
        .toList(growable: false);

    // Reflect the selection immediately. Loading previous sets is a helpful
    // enhancement, but it must never block or prevent adding an exercise.
    setState(() {
      final existing = {
        for (final exercise in exercises) exercise.name: exercise,
      };
      final updated = replaceCurrent
          ? selected
                .map(
                  (definition) =>
                      existing[definition.name] ?? _WorkoutExercise(definition),
                )
                .toList()
          : [
              ...selected
                  .where((definition) => !existing.containsKey(definition.name))
                  .map(_WorkoutExercise.new),
              ...exercises,
            ];
      exercises
        ..clear()
        ..addAll(updated);
      _updateSetCount();
    });
    await draft.persist();
    FitnessWorkoutTimerState.update(
      title: draft.liveActivityTitle,
      exerciseCount: exercises.length,
    );

    if (_hasCardioExercise) unawaited(_refreshTrackedDistance(force: true));

    if (newDefinitions.isEmpty) return;
    try {
      // Start each new exercise with the options it was last logged with.
      final added = [
        for (final exercise in exercises)
          if (newDefinitions.any((d) => d.name == exercise.name)) exercise,
      ];
      final variants = await WorkoutService.loadLatestVariants(
        added.map((exercise) => exercise.name),
      );
      if (!mounted) return;
      setState(() {
        for (final exercise in added) {
          final variant = variants[exerciseNameKey(exercise.name)];
          if (variant == null ||
              !exercises.contains(exercise) ||
              exercise.sets.any((set) => !set.isEmpty) ||
              exercises.any((other) => other.name == variant)) {
            continue;
          }
          exercise.switchTo((
            name: variant,
            category: exercise.definition.category,
          ));
        }
      });
      final names = {for (final exercise in added) exercise: exercise.name};
      final previousSets = await WorkoutService.loadLatestExerciseSets(
        names.values,
      );
      if (!mounted) return;
      setState(() {
        for (final MapEntry(key: exercise, value: name) in names.entries) {
          // Switched meanwhile: _changeVariant loads that variation's sets.
          if (!exercises.contains(exercise) ||
              exercise.historyLoaded ||
              exercise.name != name) {
            continue;
          }
          exercise.applyHistory(previousSets[name.trim().toLowerCase()] ?? []);
        }
      });
      await draft.persist();
    } catch (error) {
      debugPrint('Could not load previous exercise sets: $error');
    }
  }

  void _changeVariant(
    _WorkoutExercise exercise,
    WorkoutExerciseCatalogItem variant,
  ) {
    // Two cards with one name would merge, losing one's sets, the next time
    // the picker returns.
    if (exercises.any((other) => other.name == variant.name)) {
      showToast(context, '${variant.name} is already in this workout.');
      return;
    }
    setState(() => exercise.switchTo(variant));
    unawaited(draft.persist());
    FitnessWorkoutTimerState.update(
      title: draft.liveActivityTitle,
      exerciseCount: exercises.length,
    );
    unawaited(_restorePreviousSets());
  }

  Future<void> _saveWorkoutTemplate() async {
    if (exercises.isEmpty) {
      showToast(context, 'Add at least one exercise first.');
      return;
    }
    // Not disposed: the alert's field is still animating out.
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        void save() {
          final value = controller.text;
          if (value.trim().isEmpty) return;
          // The old field capped names at 40 characters.
          Navigator.pop(
            dialogContext,
            value.length > 40 ? value.substring(0, 40) : value,
          );
        }

        return AppleAlert(
          title: 'Save workout',
          message: 'Name it so you can start it again later.',
          content: AppleAlertField(
            controller: controller,
            placeholder: 'e.g. Push Day',
          ),
          buttons: [
            AppleAlertButton(
              'Cancel',
              onPressed: () => Navigator.pop(dialogContext),
            ),
            AppleAlertButton('Save', bold: true, onPressed: save),
          ],
        );
      },
    );
    if (name == null || !mounted) return;

    setState(() => savingTemplate = true);
    try {
      await WorkoutService.saveTemplate(
        name: name,
        exercises: exercises
            .map(
              (exercise) => WorkoutTemplateExercise(
                name: exercise.name,
                category: exercise.definition.category,
              ),
            )
            .toList(growable: false),
      );
      if (!mounted) return;
      showToast(context, '$name saved.', kind: ToastKind.success);
    } catch (error) {
      debugPrint('Could not save workout template: $error');
      if (!mounted) return;
      showToast(
        context,
        "Couldn't save the workout. Try again.",
        kind: ToastKind.error,
      );
    } finally {
      if (mounted) setState(() => savingTemplate = false);
    }
  }

  Future<void> _addSavedWorkout() async {
    final template = await Navigator.of(context).push<WorkoutTemplate>(
      MaterialPageRoute(builder: (_) => const _SavedWorkoutsScreen()),
    );
    if (template == null || !mounted) return;
    await _applyExerciseSelection(
      template.exercises
          .map(
            (exercise) => _ExerciseDefinition(
              name: exercise.name,
              category: exercise.category,
              targetSets: exercise.sets,
              targetReps: exercise.reps,
            ),
          )
          .toList(growable: false),
      replaceCurrent: false,
    );
  }

  /// When the workout ended: now, or, when Finish comes long after the last
  /// set (left running), just after that set if the user agrees. Null when
  /// they cancel to keep going.
  Future<DateTime?> _confirmWorkoutEnd() async {
    final now = DateTime.now();
    DateTime? lastSet;
    for (final set in exercises.expand(
      (exercise) => exercise.sets.expand((set) => set.rows),
    )) {
      final at = set.loggedAt;
      if (at != null && (lastSet == null || at.isAfter(lastSet))) lastSet = at;
    }
    final trimmed = forgottenWorkoutEnd(lastSet, now);
    if (trimmed == null || !trimmed.isAfter(startedAt)) return now;
    final time = DateFormat.jm();
    final choice = await showDialog<DateTime>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AppleAlert(
        title: 'End the workout at ${time.format(trimmed)}?',
        message:
            'Your last set was at ${time.format(lastSet!)}. Ending now would '
            'log ${workoutLengthLabel(now.difference(startedAt).inSeconds)}.',
        buttons: [
          AppleAlertButton(
            'End at ${time.format(trimmed)}',
            bold: true,
            onPressed: () => Navigator.pop(dialogContext, trimmed),
          ),
          AppleAlertButton(
            'Keep ${workoutLengthLabel(now.difference(startedAt).inSeconds)}',
            onPressed: () => Navigator.pop(dialogContext, now),
          ),
          AppleAlertButton(
            'Cancel',
            onPressed: () => Navigator.pop(dialogContext),
          ),
        ],
      ),
    );
    return choice;
  }

  Future<void> _finishWorkout() async {
    final units = context.read<ThemeController>().units;
    if (exercises.isEmpty) {
      showToast(context, 'Add at least one exercise first.');
      return;
    }

    final finalTrackedDistance = _hasCardioExercise
        ? await _refreshTrackedDistance(force: true)
        : null;
    if (!mounted) return;
    for (final set in exercises.expand(
      (exercise) => exercise.sets.expand((set) => set.rows),
    )) {
      set.invalid = false;
    }
    var assignedTrackedDistance = false;
    final records = <WorkoutExerciseRecord>[];
    for (final exercise in exercises) {
      if (exercise.isSportsExercise) {
        records.add(
          WorkoutExerciseRecord(
            name: exercise.definition.name,
            category: exercise.definition.category,
            sets: const [],
          ),
        );
        continue;
      }
      if (exercise.isDistanceExercise) {
        final distance =
            !assignedTrackedDistance &&
                finalTrackedDistance != null &&
                finalTrackedDistance > 0
            ? finalTrackedDistance
            : null;
        assignedTrackedDistance = true;
        records.add(
          WorkoutExerciseRecord(
            name: exercise.definition.name,
            category: exercise.definition.category,
            sets: const [],
            distanceKm: distance,
          ),
        );
        continue;
      }
      // Typed in Settings → Units, saved in lb (weightLbs).
      WorkoutSetSide? side(String lbs, String reps) {
        final weight = double.tryParse(lbs);
        final count = int.tryParse(reps);
        if (weight == null || weight < 0 || count == null || count <= 0) {
          return null;
        }
        return (weightLbs: units.liftToLbs(weight), reps: count);
      }

      // Untouched rows are dropped; half-filled ones are outlined. The
      // exercise's sets and drops are per side, its superset rows never.
      WorkoutSetRecord? record(
        _WorkoutSet set, {
        bool perSide = false,
        List<WorkoutSetRecord> drops = const [],
      }) {
        final left = side(set.lbs, set.reps);
        final right = perSide ? side(set.lbsRight, set.repsRight) : null;
        if (left == null || (perSide && right == null)) {
          set.invalid = true;
          return null;
        }
        if (right == null) {
          return WorkoutSetRecord(
            weightLbs: left.weightLbs,
            reps: left.reps,
            loggedAt: set.loggedAt,
            drops: drops,
          );
        }
        final both = WorkoutSetRecord.perSide(
          left: left,
          right: right,
          loggedAt: set.loggedAt,
        );
        return WorkoutSetRecord(
          weightLbs: both.weightLbs,
          reps: both.reps,
          loggedAt: both.loggedAt,
          left: left,
          right: right,
          drops: drops,
        );
      }

      final sets = <WorkoutSetRecord>[];
      final partnerSets = <WorkoutSetRecord>[];
      for (final set in exercise.sets) {
        final drops = [
          for (final drop in set.drops)
            if (!drop.isEmpty) ?record(drop, perSide: exercise.perSide),
        ];
        // Drops need the set they come after.
        if (!set.isEmpty || drops.isNotEmpty) {
          if (record(set, perSide: exercise.perSide, drops: drops)
              case final saved?) {
            sets.add(saved);
          }
        }
        if (set.partner case final partner? when !partner.isEmpty) {
          if (record(partner) case final saved?) partnerSets.add(saved);
        }
      }
      if (sets.isNotEmpty) {
        records.add(
          WorkoutExerciseRecord(
            name: exercise.definition.name,
            category: exercise.definition.category,
            sets: sets,
          ),
        );
      }
      if (exercise.superset case final partner? when partnerSets.isNotEmpty) {
        records.add(
          WorkoutExerciseRecord(
            name: partner.name,
            category: partner.category,
            sets: partnerSets,
            supersetWith: exercise.definition.name,
          ),
        );
      }
    }

    final firstInvalid = exercises
        .expand((exercise) => exercise.sets.expand((set) => set.rows))
        .where((set) => set.invalid)
        .firstOrNull;
    if (firstInvalid != null) {
      setState(() {});
      HapticFeedback.heavyImpact();
      SemanticsService.sendAnnouncement(
        View.of(context),
        'Add weight and reps to the outlined sets',
        Directionality.of(context),
      );
      if (firstInvalid.rowKey.currentContext case final row? when row.mounted) {
        unawaited(
          Scrollable.ensureVisible(
            row,
            alignment: .3,
            duration: const Duration(milliseconds: 300),
          ),
        );
      }
      return;
    }
    if (records.isEmpty) {
      showToast(context, 'Log at least one set first.');
      return;
    }

    final end = await _confirmWorkoutEnd();
    if (end == null || !mounted) return;

    setState(() => saving = true);
    try {
      final saved = await WorkoutService.save(
        startedAt: startedAt,
        durationSeconds: end.difference(startedAt).inSeconds,
        completedAt: end,
        exercises: records,
        shareToCircle: draft.shareToCircle,
      );
      timer?.cancel();
      _activeWorkoutDraft = null;
      await ActiveWorkoutStorage.clear();
      FitnessWorkoutTimerState.stop();
      if (!mounted) return;
      if (!saved.synced) _showSavedOffline(context, 'Workout');
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      debugPrint('Could not save workout: $error');
      setState(() => saving = false);
      showToast(
        context,
        "Couldn't save the workout. Try again.",
        kind: ToastKind.error,
      );
    }
  }

  Future<void> _cancelWorkout() async {
    final cancel = await confirmAction(
      context,
      title: 'Cancel workout?',
      message: 'This discards the workout and everything entered in it.',
      cancelLabel: 'Keep workout',
      confirmLabel: 'Cancel workout',
    );
    if (!cancel || !mounted) return;
    timer?.cancel();
    _activeWorkoutDraft = null;
    await ActiveWorkoutStorage.clear();
    if (!mounted) return;
    FitnessWorkoutTimerState.stop();
    Navigator.pop(context, false);
  }

  String get _title {
    for (final exercise in exercises) {
      final category = exercise.definition.category;
      if (category == 'Cardio' || category == 'Sports') {
        return exercise.name;
      }
    }
    return exercises.isEmpty ? 'New workout' : 'Strength workout';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final busy = saving || savingTemplate;
    final twoPane = DuoPose.of(context).twoPane;
    // Counts as part of the set fields, so adjusting rest while typing a
    // weight or reps keeps the keyboard up; any other tap still closes it.
    final rest = TextFieldTapRegion(
      child: WorkoutRestTimer(
        onDeadlineChanged: (deadline) =>
            NotificationService().updateRestTimerNotification(deadline),
        loadPreset: ActiveWorkoutStorage.readRestPreset,
        onPresetChanged: (seconds) => unawaited(
          ActiveWorkoutStorage.writeRestPreset(seconds).catchError(
            (Object error) =>
                debugPrint('Could not save rest timer preset: $error'),
          ),
        ),
      ),
    );
    return Scaffold(
      backgroundColor: colors.page,
      appBar: AppBar(
        backgroundColor: colors.page,
        elevation: 0,
        title: Text(
          _title,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        centerTitle: true,
        actions: [
          if (busy)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CupertinoActivityIndicator(radius: 9),
              ),
            )
          else
            IosPullDownMenu<String>(
              tooltip: 'Workout actions',
              onSelected: (action) => switch (action) {
                'template' => _saveWorkoutTemplate(),
                _ => _cancelWorkout(),
              },
              actions: const [
                IosMenuAction(
                  value: 'template',
                  label: 'Save as template',
                  icon: CupertinoIcons.bookmark,
                ),
                IosMenuAction(
                  value: 'cancel',
                  label: 'Cancel workout',
                  icon: CupertinoIcons.trash,
                  destructive: true,
                ),
              ],
            ),
          const SizedBox(width: 6),
        ],
      ),
      // Unfolded, the rest bar stays under the timer on the right.
      bottomNavigationBar: twoPane ? null : rest,
      body: _buildBody(
        rest,
        top: [
          Container(
            padding: const EdgeInsets.fromLTRB(18, 16, 16, 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: const Color(0xFFAA91FF).withValues(alpha: .6),
              ),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF5844ED), Color(0xFF3529AD)],
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '●  In progress',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFE8E0FF),
                        ),
                      ),
                      DefaultTextStyle.merge(
                        style: const TextStyle(color: Colors.white),
                        child: _WorkoutElapsedLabel(startedAt: startedAt),
                      ),
                      ValueListenableBuilder<int>(
                        valueListenable: _setCount,
                        builder: (_, totalSets, _) => Text(
                          '${exercises.length} ${exercises.length == 1 ? 'exercise' : 'exercises'}'
                          '${totalSets == 0 ? '' : ' · $totalSets ${totalSets == 1 ? 'set' : 'sets'}'}',
                          style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFFF1ECFF),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton(
                  onPressed: busy ? null : _finishWorkout,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF4B3BD9),
                    disabledBackgroundColor: Colors.white.withValues(alpha: .7),
                    minimumSize: const Size(96, 48),
                    shape: const StadiumBorder(),
                  ),
                  child: saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CupertinoActivityIndicator(radius: 9),
                        )
                      : const Text(
                          'Finish',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: _purple.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    CupertinoIcons.person_2_fill,
                    color: _purple,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Share to Circle',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colors.textPrimary,
                        ),
                      ),
                      Text(
                        draft.shareToCircle
                            ? 'Your Circle can see this workout'
                            : 'Private to you',
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                Semantics(
                  label: 'Share to Circle',
                  child: CupertinoSwitch(
                    value: draft.shareToCircle,
                    activeTrackColor: _purple,
                    onChanged: busy ? null : (_) => _toggleCircleSharing(),
                  ),
                ),
              ],
            ),
          ),
        ],
        exerciseCards: [
          if (exercises.isNotEmpty) ...[
            const SizedBox(height: 6),
            const _SectionHeader('Exercises'),
            const SizedBox(height: 4),
          ],
          for (final exercise in exercises) ...[
            _WorkoutExerciseCard(
              key: ObjectKey(exercise),
              exercise: exercise,
              distanceDisplay: _distanceDisplay,
              onVariantChanged: (variant) => _changeVariant(exercise, variant),
              onChanged: () {
                _updateSetCount();
                unawaited(draft.persist());
              },
              onRemove: () async {
                final filled = exercise.sets.where(
                  (set) => set.rows.any((row) => !row.isEmpty),
                );
                if (filled.isNotEmpty &&
                    !await confirmAction(
                      context,
                      title: 'Remove ${exercise.name}?',
                      message: filled.length == 1
                          ? 'Its set will be deleted.'
                          : 'Its ${filled.length} sets will be deleted.',
                      confirmLabel: 'Remove',
                    )) {
                  return;
                }
                if (!mounted) return;
                setState(() => exercises.remove(exercise));
                _updateSetCount();
                unawaited(draft.persist());
                FitnessWorkoutTimerState.update(
                  title: draft.liveActivityTitle,
                  exerciseCount: exercises.length,
                );
              },
            ),
            const SizedBox(height: 10),
          ],
        ],
        actions: [
          const SizedBox(height: 12),
          SizedBox(
            height: 52,
            child: FilledButton.icon(
              onPressed: _addExercises,
              icon: const Icon(CupertinoIcons.add),
              label: const Text(
                'Add exercise',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: _purple,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: _addSavedWorkout,
            style: TextButton.styleFrom(foregroundColor: _purple),
            icon: const Icon(CupertinoIcons.text_badge_plus),
            label: const Text(
              'Add saved workout',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  /// One list on a phone. On an unfolded iPhone Duo the timer, the add
  /// buttons and the rest bar keep the right pane, where the closed phone
  /// had them, and the exercises take the left.
  Widget _buildBody(
    Widget rest, {
    required List<Widget> top,
    required List<Widget> exerciseCards,
    required List<Widget> actions,
  }) {
    if (!DuoPose.of(context).twoPane) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
        children: [...top, ...exerciseCards, ...actions],
      );
    }
    return DuoPanes(
      opens: false,
      cover: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(0, 8, 18, 24),
              children: [...top, ...actions],
            ),
          ),
          rest,
        ],
      ),
      extra: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 0, 24),
        children: exerciseCards,
      ),
    );
  }
}

/// Ticks the workout clock in isolation so the surrounding exercise list does
/// not rebuild once per second.
class _WorkoutElapsedLabel extends StatefulWidget {
  const _WorkoutElapsedLabel({required this.startedAt});

  final DateTime startedAt;

  @override
  State<_WorkoutElapsedLabel> createState() => _WorkoutElapsedLabelState();
}

class _WorkoutElapsedLabelState extends State<_WorkoutElapsedLabel> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = DateTime.now().difference(widget.startedAt).inSeconds;
    final elapsed =
        '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Text(
      elapsed,
      style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w800),
    );
  }
}

class _SavedWorkoutsScreen extends StatefulWidget {
  const _SavedWorkoutsScreen();

  @override
  State<_SavedWorkoutsScreen> createState() => _SavedWorkoutsScreenState();
}

class _SavedWorkoutsScreenState extends State<_SavedWorkoutsScreen> {
  String _search = '';
  String? _selectedId;
  final Set<String> _deletingIds = {};

  Future<void> _deleteTemplate(WorkoutTemplate template) async {
    final confirmed = await confirmAction(
      context,
      title: 'Delete "${template.name}"?',
      message: "Workouts you've already completed stay in your history.",
      confirmLabel: 'Delete',
    );
    if (!confirmed || !mounted) return;

    setState(() => _deletingIds.add(template.id));
    try {
      await WorkoutService.deleteTemplate(template.id);
      if (!mounted) return;
      setState(() {
        _deletingIds.remove(template.id);
        if (_selectedId == template.id) _selectedId = null;
      });
      showToast(context, '${template.name} deleted.');
    } catch (error) {
      debugPrint('Could not delete workout template: $error');
      if (!mounted) return;
      setState(() => _deletingIds.remove(template.id));
      showToast(
        context,
        "Couldn't delete the workout. Try again.",
        kind: ToastKind.error,
      );
    }
  }

  @override
  Widget build(
    BuildContext context,
  ) => VisibleStreamBuilder<List<WorkoutTemplate>>(
    stream: WorkoutService.watchTemplates(),
    builder: (context, snapshot) {
      final query = _search.trim().toLowerCase();
      final templates = (snapshot.data ?? const <WorkoutTemplate>[])
          .where(
            (template) =>
                query.isEmpty ||
                template.name.toLowerCase().contains(query) ||
                template.exercises.any(
                  (exercise) => exercise.name.toLowerCase().contains(query),
                ),
          )
          .toList(growable: false);
      final selected = snapshot.data
          ?.where((template) => template.id == _selectedId)
          .firstOrNull;

      return Scaffold(
        backgroundColor: context.vivordoColors.page,
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                    Expanded(
                      child: Text(
                        'Add Workout',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: context.vivordoColors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 64),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: 'Search saved workouts',
                    prefixIcon: const Icon(CupertinoIcons.search),
                    filled: true,
                    fillColor: context.vivordoColors.input,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide(
                        color: context.vivordoColors.border,
                      ),
                    ),
                  ),
                  onChanged: (value) => setState(() => _search = value),
                  onTapOutside: (_) =>
                      FocusManager.instance.primaryFocus?.unfocus(),
                ),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: ListView(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
                  children: [
                    const _PickerSectionTitle('Saved workouts'),
                    if (snapshot.connectionState == ConnectionState.waiting &&
                        !snapshot.hasData)
                      const Padding(
                        padding: EdgeInsets.all(40),
                        child: Center(
                          child: CupertinoActivityIndicator(color: _purple),
                        ),
                      )
                    else if (templates.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(
                          child: Text(
                            query.isEmpty
                                ? 'No saved workouts yet.'
                                : 'No saved workouts found.',
                            style: const TextStyle(color: _muted),
                          ),
                        ),
                      )
                    else
                      Container(
                        decoration: BoxDecoration(
                          color: context.vivordoColors.card,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: context.vivordoColors.border,
                          ),
                        ),
                        child: Column(
                          children: [
                            for (
                              var index = 0;
                              index < templates.length;
                              index++
                            ) ...[
                              _SavedWorkoutPickerRow(
                                template: templates[index],
                                selected: templates[index].id == _selectedId,
                                deleting: _deletingIds.contains(
                                  templates[index].id,
                                ),
                                onTap: () => setState(
                                  () => _selectedId =
                                      templates[index].id == _selectedId
                                      ? null
                                      : templates[index].id,
                                ),
                                onDelete: () =>
                                    _deleteTemplate(templates[index]),
                              ),
                              if (index < templates.length - 1)
                                const Divider(height: 1, indent: 72),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
            decoration: BoxDecoration(
              color: context.vivordoColors.card,
              border: Border(
                top: BorderSide(color: context.vivordoColors.border),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  selected == null
                      ? '0 workouts selected'
                      : '1 workout selected',
                  style: const TextStyle(color: _muted),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: selected == null
                      ? null
                      : () => Navigator.pop(context, selected),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(54),
                    backgroundColor: _purple,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Add to Workout',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _SavedWorkoutPickerRow extends StatelessWidget {
  const _SavedWorkoutPickerRow({
    required this.template,
    required this.selected,
    required this.deleting,
    required this.onTap,
    required this.onDelete,
  });

  final WorkoutTemplate template;
  final bool selected;
  final bool deleting;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? context.vivordoColors.cardMuted : Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: _purple.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.fitness_center_rounded, color: _purple),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          template.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: context.vivordoColors.textPrimary,
                          ),
                        ),
                      ),
                      if (template.fromVivordoAi) ...[
                        const SizedBox(width: 5),
                        const Tooltip(
                          message: 'Suggested by Vivordo AI',
                          child: Icon(
                            CupertinoIcons.sparkles,
                            size: 15,
                            color: _purple,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      '${template.exercises.length} ${template.exercises.length == 1 ? 'exercise' : 'exercises'}',
                      if (template.targetSets case final sets?) '$sets sets',
                      template.exercises
                          .map((exercise) => exercise.name)
                          .join(', '),
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _muted, height: 1.3),
                  ),
                ],
              ),
            ),
            if (deleting)
              const SizedBox(
                width: 24,
                height: 24,
                child: CupertinoActivityIndicator(radius: 12),
              )
            else ...[
              IconButton(
                onPressed: onDelete,
                tooltip: 'Delete saved workout',
                icon: const Icon(CupertinoIcons.delete),
                color: Colors.redAccent,
              ),
              Icon(
                selected
                    ? CupertinoIcons.checkmark_circle_fill
                    : CupertinoIcons.circle,
                color: selected ? _purple : _muted,
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _ExerciseDefinition {
  const _ExerciseDefinition({
    required this.name,
    required this.category,
    this.isCustom = false,
    this.targetSets,
    this.targetReps,
  });

  final String name;
  final String category;

  /// From a saved workout with targets: how many set rows to start with and
  /// the reps to hint in them.
  final int? targetSets;
  final String? targetReps;

  /// True for exercises the user created, false for catalog defaults.
  /// Derived from the source the exercise was loaded from, never persisted on
  /// the workout record.
  final bool isCustom;
}

class _WorkoutSet {
  _WorkoutSet({this.previous});

  WorkoutSetRecord? previous;

  /// The set, or its left side when the exercise is logged per side.
  String lbs = '';
  String reps = '';

  /// The right side; empty unless the exercise is logged per side.
  String lbsRight = '';
  String repsRight = '';

  /// When reps were first entered: roughly when the set was done.
  DateTime? loggedAt;

  /// Half filled in when Finish was tapped; outlined until edited.
  bool invalid = false;

  /// Finds the row to scroll to when [invalid].
  final rowKey = GlobalKey();

  /// Drop set: lighter rows straight after this set.
  final List<_WorkoutSet> drops = [];

  /// The superset exercise's row done after this set.
  _WorkoutSet? partner;

  bool get isEmpty =>
      [lbs, reps, lbsRight, repsRight].every((value) => value.trim().isEmpty);

  /// This row, its drops and its superset row.
  Iterable<_WorkoutSet> get rows => [this, ...drops, ?partner];

  Map<String, dynamic> toJson() => {
    'lbs': lbs,
    'reps': reps,
    if (lbsRight.isNotEmpty) 'lbsRight': lbsRight,
    if (repsRight.isNotEmpty) 'repsRight': repsRight,
    'previous': previous?.toMap(),
    'loggedAt': ?loggedAt?.toIso8601String(),
    if (drops.isNotEmpty) 'drops': [for (final drop in drops) drop.toJson()],
    'partner': ?partner?.toJson(),
  };

  static _WorkoutSet fromJson(Map<String, dynamic> map) {
    final set = _WorkoutSet(previous: _previousSetFromJson(map['previous']))
      ..lbs = map['lbs'] as String? ?? ''
      ..reps = map['reps'] as String? ?? ''
      ..lbsRight = map['lbsRight'] as String? ?? ''
      ..repsRight = map['repsRight'] as String? ?? ''
      ..loggedAt = DateTime.tryParse(map['loggedAt'] as String? ?? '');
    for (final drop in map['drops'] as List? ?? const []) {
      if (drop is Map) set.drops.add(fromJson(Map<String, dynamic>.from(drop)));
    }
    if (map['partner'] case final Map partner) {
      set.partner = fromJson(Map<String, dynamic>.from(partner));
    }
    return set;
  }
}

WorkoutSetRecord? _previousSetFromJson(dynamic value) {
  if (value is! Map) return null;
  final weight = value['weightLbs'];
  final reps = value['reps'];
  if (weight is! num || reps is! num || !weight.isFinite || !reps.isFinite) {
    return null;
  }
  return WorkoutSetRecord(
    weightLbs: weight.toDouble(),
    reps: reps.toInt(),
    left: WorkoutSetRecord.sideFromMap(value['left']),
    right: WorkoutSetRecord.sideFromMap(value['right']),
  );
}

class _WorkoutExercise {
  _WorkoutExercise(
    this.definition, {
    List<WorkoutSetRecord> previousSets = const [],
  }) : previousSets = List.of(previousSets),
       sets = [
         for (var i = 0; i < (definition.targetSets ?? 2); i++)
           _WorkoutSet(previous: previousSets.elementAtOrNull(i)),
       ];

  _ExerciseDefinition definition;
  final List<WorkoutSetRecord> previousSets;
  bool historyLoaded = false;

  /// Becomes [variant] of the same exercise, keeping the sets. Previous is
  /// per name, so it's cleared for _restorePreviousSets to reload.
  void switchTo(WorkoutExerciseCatalogItem variant) {
    final wasOneSided = _isOneSided(name);
    definition = _ExerciseDefinition(
      name: variant.name,
      category: variant.category,
      targetSets: definition.targetSets,
      targetReps: definition.targetReps,
    );
    previousSets.clear();
    historyLoaded = false;
    for (final set in sets) {
      set.previous = null;
    }
    // Single arm or leg is logged a side at a time; leaving it goes back.
    final oneSided = _isOneSided(name);
    if (sets.every((set) => set.isEmpty)) {
      // Nothing typed: start fresh; this variant's history may turn it on.
      perSide = oneSided;
    } else if (oneSided ? !perSide : wasOneSided && perSide) {
      togglePerSide();
    }
  }

  static bool _isOneSided(String name) =>
      splitExerciseOptions(
        name,
        isExercise: ExerciseCatalogService.isExercise,
      ).options.any(
        (o) => const {'single arm', 'single leg'}.contains(o.toLowerCase()),
      );

  void applyHistory(List<WorkoutSetRecord> history) {
    previousSets
      ..clear()
      ..addAll(history);
    historyLoaded = true;
    // Logged per side last time: start that way again, before any typing.
    if ((history.firstOrNull?.isPerSide ?? false) &&
        sets.every((set) => set.isEmpty)) {
      perSide = true;
    }
    for (var i = 0; i < sets.length; i++) {
      sets[i].previous ??= history.elementAtOrNull(i);
    }
  }

  final List<_WorkoutSet> sets;
  String distanceKm = '';

  /// Each set is logged as a left and a right side (single arm or leg).
  bool perSide = false;

  /// Turning it off drops the right sides, so they can't make a set invalid.
  void togglePerSide() {
    perSide = !perSide;
    if (perSide) return;
    for (final row in [
      for (final set in sets) ...[set, ...set.drops],
    ]) {
      row
        ..lbsRight = ''
        ..repsRight = '';
    }
  }

  /// Done one set at a time straight after each set of this exercise.
  _ExerciseDefinition? superset;

  /// The superset exercise's last sets, for its rows' Previous.
  final List<WorkoutSetRecord> supersetPrevious = [];

  /// A new set row, with a superset row under it when there is a superset.
  _WorkoutSet newSet() {
    final index = sets.length;
    final partners = sets.where((set) => set.partner != null).length;
    return _WorkoutSet(previous: previousSets.elementAtOrNull(index))
      ..partner = superset == null
          ? null
          : _WorkoutSet(previous: supersetPrevious.elementAtOrNull(partners));
  }

  /// Sets or clears the superset, with fresh rows for it under set [from]
  /// and every set after it.
  void setSuperset(_ExerciseDefinition? partner, {int from = 0}) {
    superset = partner;
    supersetPrevious.clear();
    for (final (index, set) in sets.indexed) {
      set.partner = partner == null || index < from ? null : _WorkoutSet();
    }
  }

  /// Superset rows for set [from] onwards, where they're missing.
  void addSupersetRows(int from) {
    for (final set in sets.skip(from)) {
      set.partner ??= _WorkoutSet();
    }
    _previousForPartners();
  }

  void applySupersetHistory(List<WorkoutSetRecord> history) {
    supersetPrevious
      ..clear()
      ..addAll(history);
    _previousForPartners();
  }

  /// The superset's last sets, in order, on its rows.
  void _previousForPartners() {
    final partners = sets.map((set) => set.partner).nonNulls;
    for (final (index, partner) in partners.indexed) {
      partner.previous ??= supersetPrevious.elementAtOrNull(index);
    }
  }

  String get name => definition.name;

  /// "Target 4 × 6-8", or null without targets.
  String? get targetLabel => definition.targetSets == null
      ? null
      : 'Target ${definition.targetSets} × ${definition.targetReps ?? '—'}';
  bool get isDistanceExercise => definition.category == 'Cardio';
  bool get isSportsExercise => definition.category == 'Sports';

  Map<String, dynamic> toJson() => {
    'name': definition.name,
    'category': definition.category,
    'targetSets': ?definition.targetSets,
    'targetReps': ?definition.targetReps,
    'distanceKm': distanceKm,
    if (perSide) 'perSide': true,
    'historyLoaded': historyLoaded,
    'previousSets': previousSets.map((s) => s.toMap()).toList(),
    'sets': sets.map((set) => set.toJson()).toList(),
    if (superset case final partner?) ...{
      'superset': {'name': partner.name, 'category': partner.category},
      'supersetPrevious': supersetPrevious.map((s) => s.toMap()).toList(),
    },
  };

  factory _WorkoutExercise.fromJson(Map<String, dynamic> json) {
    final exercise = _WorkoutExercise(
      _ExerciseDefinition(
        name: json['name'] as String? ?? 'Exercise',
        category: json['category'] as String? ?? 'Other',
        targetSets: (json['targetSets'] as num?)?.toInt(),
        targetReps: json['targetReps'] as String?,
      ),
      previousSets: (json['previousSets'] as List? ?? [])
          .map(_previousSetFromJson)
          .whereType<WorkoutSetRecord>()
          .toList(),
    );
    exercise.historyLoaded = json['historyLoaded'] == true;
    exercise.distanceKm = json['distanceKm'] as String? ?? '';
    exercise.perSide = json['perSide'] == true;
    final savedSets = json['sets'];
    if (savedSets is List) {
      exercise.sets
        ..clear()
        ..addAll(
          savedSets.whereType<Map>().map(
            (value) => _WorkoutSet.fromJson(Map<String, dynamic>.from(value)),
          ),
        );
    }
    if (json['superset'] case final Map partner) {
      exercise.superset = _ExerciseDefinition(
        name: partner['name'] as String? ?? 'Exercise',
        category: partner['category'] as String? ?? 'Other',
      );
      exercise.supersetPrevious.addAll(
        (json['supersetPrevious'] as List? ?? [])
            .map(_previousSetFromJson)
            .whereType<WorkoutSetRecord>(),
      );
    }
    return exercise;
  }
}

/// Exercises the same draft codec used when resuming a workout.
@visibleForTesting
Map<String, dynamic> roundTripWorkoutExerciseForTesting(
  Map<String, dynamic> json, {
  List<WorkoutSetRecord>? recoveredHistory,
}) {
  final exercise = _WorkoutExercise.fromJson(json);
  if (recoveredHistory != null) exercise.applyHistory(recoveredHistory);
  return exercise.toJson();
}

/// Builds the production card without starting health/Firebase services.
@visibleForTesting
Widget workoutExerciseCardForTesting({
  required Map<String, dynamic> initialExercise,
  required ValueNotifier<({double? km, bool loading})> distance,
  required ValueChanged<Map<String, dynamic>> onChanged,
  ValueChanged<WorkoutExerciseCatalogItem>? onVariantChanged,
}) {
  final exercise = _WorkoutExercise.fromJson(initialExercise);
  return _WorkoutExerciseCard(
    key: ObjectKey(exercise),
    exercise: exercise,
    distanceDisplay: distance,
    onChanged: () => onChanged(exercise.toJson()),
    onRemove: () {},
    onVariantChanged: onVariantChanged,
  );
}

/// A bubble over the screen, pointing at [anchor], offering [group]'s
/// options as pills. Returns the option tapped, '' for none, or null when
/// dismissed.
Future<String?> _showOptionBubble(
  BuildContext anchor, {
  required ExerciseOptionGroup group,
  required Color color,
  required String selected,
}) {
  final box = anchor.findRenderObject()! as RenderBox;
  final chip = box.localToGlobal(Offset.zero) & box.size;
  return showGeneralDialog<String>(
    context: anchor,
    barrierDismissible: true,
    barrierLabel: 'Close ${group.name}',
    barrierColor: Colors.black.withValues(alpha: .18),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (context, _, _) {
      final screen = MediaQuery.sizeOf(context);
      final padding = MediaQuery.paddingOf(context);
      final width = math.min(screen.width - 32, 320.0);
      final left = (chip.center.dx - width / 2).clamp(
        16.0,
        screen.width - 16 - width,
      );
      // Below the chip unless it sits in the bottom third of the screen.
      final below = chip.bottom < screen.height * 2 / 3;
      final colors = context.vivordoColors;
      final dark = Theme.of(context).brightness == Brightness.dark;
      final surface = dark ? const Color(0xFF2A2A31) : Colors.white;
      final pointer = Transform.rotate(
        angle: math.pi / 4,
        child: Container(width: 14, height: 14, color: surface),
      );
      Widget pill(String value, String text) {
        final on = value == selected || (value.isEmpty && selected.isEmpty);
        return GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            Navigator.pop(context, value);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: on ? color : color.withValues(alpha: .12),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: on ? Colors.white : color,
              ),
            ),
          ),
        );
      }

      final bubble = Material(
        color: surface,
        elevation: 14,
        shadowColor: Colors.black.withValues(alpha: dark ? .5 : .22),
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                group.name,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final value in group.options) pill(value, value),
                  pill('', 'None'),
                ],
              ),
            ],
          ),
        ),
      );
      final arrowX = (chip.center.dx - left - 7).clamp(14.0, width - 28);
      return Stack(
        children: [
          Positioned(
            left: left,
            width: width,
            top: below ? chip.bottom + 6 : null,
            bottom: below ? null : screen.height - chip.top + 6,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight:
                    (below
                        ? screen.height - chip.bottom - padding.bottom
                        : chip.top - padding.top) -
                    24,
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  bubble,
                  Positioned(
                    left: arrowX,
                    top: below ? -6 : null,
                    bottom: below ? null : -6,
                    child: pointer,
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween(begin: .92, end: 1.0).animate(curved),
          alignment: Alignment(
            (chip.center.dx / MediaQuery.sizeOf(context).width) * 2 - 1,
            (chip.center.dy / MediaQuery.sizeOf(context).height) * 2 - 1,
          ),
          child: child,
        ),
      );
    },
  );
}

class _WorkoutExerciseCard extends StatefulWidget {
  const _WorkoutExerciseCard({
    super.key,
    required this.exercise,
    required this.distanceDisplay,
    required this.onChanged,
    required this.onRemove,
    this.onVariantChanged,
  });

  final _WorkoutExercise exercise;
  final ValueNotifier<({double? km, bool loading})> distanceDisplay;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  /// Switches to another variation of the exercise; null hides Details.
  final ValueChanged<WorkoutExerciseCatalogItem>? onVariantChanged;

  @override
  State<_WorkoutExerciseCard> createState() => _WorkoutExerciseCardState();
}

class _WorkoutExerciseCardState extends State<_WorkoutExerciseCard> {
  _WorkoutExercise get exercise => widget.exercise;
  void onRemove() => widget.onRemove();
  void onChanged() {
    setState(() {});
    widget.onChanged();
  }

  /// The exercise without its options, and the options chosen.
  ({String base, List<String> options}) get _split => splitExerciseOptions(
    exercise.name,
    isExercise: ExerciseCatalogService.isExercise,
  );

  /// Switches to [base] with [selected]: presets in group order, then the
  /// person's own options in the order chosen.
  static String _withOptions(
    String base,
    List<ExerciseOptionGroup> presets,
    Set<String> selected,
  ) {
    final preset = {for (final group in presets) ...group.options};
    return exerciseWithOptions(base, [
      for (final group in presets) ...group.options.where(selected.contains),
      ...selected.where((option) => !preset.contains(option)),
    ]);
  }

  void _switchTo(String name) {
    if (name == exercise.name) return;
    widget.onVariantChanged?.call((
      name: name,
      category: exercise.definition.category,
    ));
  }

  /// One chosen option, in its group's colour. Tapping it offers the rest of
  /// that group for a quick switch; an option of the person's own opens
  /// Details.
  Widget _optionChip(String option, List<ExerciseOptionGroup> presets) {
    final groupIndex = presets.indexWhere((g) => g.options.contains(option));
    final color = groupIndex < 0
        ? _muted
        : _optionGroupColors[groupIndex % _optionGroupColors.length];
    final label = Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        option,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
    if (groupIndex < 0) {
      return GestureDetector(onTap: _showDetails, child: label);
    }
    final group = presets[groupIndex];
    final current = _split.options.toSet();
    return Builder(
      builder: (chipContext) => GestureDetector(
        onTap: () async {
          HapticFeedback.selectionClick();
          final value = await _showOptionBubble(
            chipContext,
            group: group,
            color: color,
            selected: option,
          );
          if (value == null || !mounted) return;
          _switchTo(
            _withOptions(_split.base, presets, {
              ...current.where((o) => !group.options.contains(o)),
              if (value.isNotEmpty) value,
            }),
          );
        },
        child: label,
      ),
    );
  }

  /// The catalog's preset options for the exercise, then any the person has
  /// added. Done switches the card to the base plus what's chosen.
  Future<void> _showDetails() async {
    final (:base, options: current) = _split;
    final presets = ExerciseCatalogService.optionsFor(base);
    final presetOptions = {for (final group in presets) ...group.options};
    final selected = {...current};
    final custom = [...current.where((o) => !presetOptions.contains(o))];
    // Not disposed: the sheet's field is still animating out.
    final controller = TextEditingController();
    StateSetter? setSheet;
    unawaited(
      WorkoutService.loadExerciseOptions(base)
          .then((saved) {
            final fresh = saved.where(
              (o) => !presetOptions.contains(o) && !custom.contains(o),
            );
            if (fresh.isEmpty) return;
            custom.addAll(fresh);
            setSheet?.call(() {});
          })
          .catchError((_) {}),
    );

    String compose() => _withOptions(base, presets, selected);

    void toggle(String option) {
      if (!selected.remove(option)) {
        // Within a group a person picks one: Seated or Standing, never both.
        for (final group in presets) {
          if (group.options.contains(option)) {
            selected.removeAll(group.options);
          }
        }
        selected.add(option);
      }
    }

    void addOption() {
      final typed = cleanExerciseOption(controller.text);
      controller.clear();
      if (typed.isEmpty) return;
      final existing = [
        ...presetOptions,
        ...custom,
      ].where((o) => o.toLowerCase() == typed.toLowerCase());
      final option = existing.firstOrNull ?? typed;
      if (existing.isEmpty) {
        custom.add(option);
        unawaited(
          WorkoutService.saveExerciseOption(base, option).catchError((_) {}),
        );
      }
      if (!selected.contains(option)) toggle(option);
    }

    final tint = appleTint(context);
    final colors = context.vivordoColors;

    // One row per group, like Repeat on an event: the choice on the right,
    // a pull-down with a checkmark to change it.
    Widget groupRow(ExerciseOptionGroup group, StateSetter setSheetState) {
      final choice = group.options.where(selected.contains).firstOrNull;
      return IosPullDownMenu<String>(
        tooltip: group.name,
        onSelected: (option) {
          HapticFeedback.selectionClick();
          setSheetState(() {
            if (option.isEmpty) {
              selected.removeAll(group.options);
            } else if (!selected.contains(option)) {
              toggle(option);
            }
          });
        },
        actions: [
          IosMenuAction(value: '', label: 'None', checked: choice == null),
          for (final option in group.options)
            IosMenuAction(
              value: option,
              label: option,
              checked: option == choice,
            ),
        ],
        // No onTap: the tap belongs to the menu button.
        child: AppleFormRow(
          label: group.name,
          value: choice ?? 'None',
          trailing: Icon(
            CupertinoIcons.chevron_up_chevron_down,
            size: 15,
            color: colors.textSecondary.withValues(alpha: .6),
          ),
        ),
      );
    }

    final chosen = await showAppleSheet<String>(
      context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          setSheet = setSheetState;
          final logsAs = 'Logs as ${compose()}.';
          return AppleFormSheet(
            title: base,
            onDone: () {
              addOption();
              Navigator.pop(sheetContext, compose());
            },
            children: [
              if (presets.isNotEmpty)
                AppleFormGroup(
                  footer: logsAs,
                  children: [
                    for (final group in presets) groupRow(group, setSheetState),
                  ],
                ),
              AppleFormGroup(
                header: 'Your options',
                footer: presets.isEmpty ? logsAs : null,
                children: [
                  for (final option in custom)
                    AppleFormRow(
                      label: option,
                      trailing: selected.contains(option)
                          ? Icon(CupertinoIcons.checkmark_alt, color: tint)
                          : null,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setSheetState(() => toggle(option));
                      },
                    ),
                  AppleFormTextRow(
                    controller: controller,
                    placeholder: 'Add an option, e.g. Pause',
                    textCapitalization: TextCapitalization.sentences,
                  ),
                  AppleFormRow(
                    label: 'Add Option',
                    leading: Icon(
                      CupertinoIcons.add_circled_solid,
                      color: tint,
                    ),
                    onTap: () => setSheetState(addOption),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    setSheet = null;
    if (chosen != null) _switchTo(chosen);
  }

  static final _outlined = OutlinedButton.styleFrom(
    minimumSize: const Size.fromHeight(46),
    side: const BorderSide(color: _purple),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );

  /// The + after set [index]: a drop set there, or a superset from there.
  void _addAfter(int index, String choice) => choice == 'drop'
      ? _addDrop(exercise.sets[index])
      : _pickSuperset(from: index);

  /// A drop under [set], about 25% lighter than the row above it.
  void _addDrop(_WorkoutSet set) {
    final above = set.drops.isEmpty ? set : set.drops.last;
    final step = context.read<ThemeController>().units.liftWeight == MassUnit.kg
        ? 2.5
        : 5;
    // About 25% lighter, to the step; empty when there's no weight above.
    String lighter(String weight) {
      final value = double.tryParse(weight);
      if (value == null || value <= 0) return '';
      final next = math.max(step, (value * .75 / step).round() * step);
      return next == next.roundToDouble() ? '${next.round()}' : '$next';
    }

    set.drops.add(
      _WorkoutSet()
        ..lbs = lighter(above.lbs)
        ..lbsRight = exercise.perSide ? lighter(above.lbsRight) : '',
    );
    onChanged();
  }

  /// The superset exercise, picked on the Add Exercise screen, for set
  /// [from] and every set after it.
  Future<void> _pickSuperset({required int from}) async {
    final picked = await Navigator.of(context).push<List<_ExerciseDefinition>>(
      MaterialPageRoute(
        builder: (_) => _AddExerciseScreen(
          initiallySelected: [?exercise.superset],
          supersetFor: exercise.name,
        ),
      ),
    );
    final partner = picked?.firstOrNull;
    if (partner == null || !mounted) return;
    if (partner.name == exercise.superset?.name) {
      exercise.addSupersetRows(from);
      onChanged();
      return;
    }
    if (!await _changeSuperset(partner, from: from)) return;
    try {
      final history = await WorkoutService.loadLatestExerciseSets([
        partner.name,
      ]);
      if (!mounted || exercise.superset?.name != partner.name) return;
      exercise.applySupersetHistory(
        history[partner.name.trim().toLowerCase()] ?? [],
      );
      onChanged();
    } catch (error) {
      debugPrint('Could not load previous superset sets: $error');
    }
  }

  /// Swaps or removes the superset, checking first when its rows have
  /// anything in them. False when the user keeps them.
  Future<bool> _changeSuperset(
    _ExerciseDefinition? partner, {
    int from = 0,
  }) async {
    final current = exercise.superset;
    final filled = exercise.sets.any((set) => set.partner?.isEmpty == false);
    if (current != null &&
        filled &&
        !await confirmAction(
          context,
          title: partner == null
              ? 'Remove the superset?'
              : 'Change the superset?',
          message:
              'The ${current.name} sets entered with ${exercise.name} will '
              'be removed.',
          confirmLabel: partner == null ? 'Remove' : 'Change',
          destructive: true,
        )) {
      return false;
    }
    if (!mounted) return false;
    exercise.setSuperset(partner, from: from);
    onChanged();
    return true;
  }

  @override
  Widget build(BuildContext context) => _Card(
    child: Column(
      children: [
        Row(
          children: [
            _ExerciseIcon(exercise: exercise.definition),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.onVariantChanged == null
                        ? exercise.name
                        : _split.base,
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (widget.onVariantChanged != null)
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 34),
                          onPressed: _showDetails,
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Details',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: _purple,
                                ),
                              ),
                              SizedBox(width: 2),
                              Icon(
                                CupertinoIcons.chevron_right,
                                size: 13,
                                color: _purple,
                              ),
                            ],
                          ),
                        ),
                        for (final option in _split.options)
                          _optionChip(
                            option,
                            ExerciseCatalogService.optionsFor(_split.base),
                          ),
                      ],
                    ),
                  if (exercise.targetLabel case final target?
                      when !exercise.isDistanceExercise &&
                          !exercise.isSportsExercise) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: _purple.withValues(alpha: .14),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        target,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _purple,
                        ),
                      ),
                    ),
                  ],
                  if (exercise.superset case final partner?) ...[
                    const SizedBox(height: 4),
                    _SupersetTag(
                      name: partner.name,
                      // A swap keeps the rows where they start.
                      onChange: () => _pickSuperset(
                        from: math.max(
                          0,
                          exercise.sets.indexWhere((s) => s.partner != null),
                        ),
                      ),
                      onRemove: () => _changeSuperset(null),
                    ),
                  ],
                ],
              ),
            ),
            IosPullDownMenu<String>(
              tooltip: 'Exercise actions',
              icon: CupertinoIcons.ellipsis,
              onSelected: (action) {
                if (action != 'sides') return onRemove();
                HapticFeedback.selectionClick();
                exercise.togglePerSide();
                onChanged();
              },
              actions: [
                if (!exercise.isDistanceExercise && !exercise.isSportsExercise)
                  IosMenuAction(
                    value: 'sides',
                    label: exercise.perSide
                        ? 'Log both sides together'
                        : 'Log each side',
                    icon: CupertinoIcons.arrow_left_right,
                  ),
                const IosMenuAction(
                  value: 'remove',
                  label: 'Remove exercise',
                  icon: CupertinoIcons.minus_circle,
                  destructive: true,
                ),
              ],
            ),
          ],
        ),
        const Divider(height: 26),
        if (exercise.isSportsExercise)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(
              color: context.vivordoColors.cardMuted,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Row(
              children: [
                Icon(CupertinoIcons.timer, color: _purple, size: 20),
                SizedBox(width: 9),
                Expanded(
                  child: Text(
                    'Time is tracked by the workout timer.',
                    style: TextStyle(
                      color: _muted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          )
        else if (exercise.isDistanceExercise)
          ValueListenableBuilder<({double? km, bool loading})>(
            valueListenable: widget.distanceDisplay,
            builder: (context, distance, _) => Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              decoration: BoxDecoration(
                color: context.vivordoColors.cardMuted,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  if (distance.loading)
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CupertinoActivityIndicator(radius: 10),
                    )
                  else
                    const Icon(CupertinoIcons.map, color: _purple, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          distance.km == null
                              ? 'Tracking distance automatically'
                              : _units(
                                  context,
                                ).formatDistance(distance.km!, decimals: 2),
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        const Text(
                          'Using walking and running distance from Apple Health',
                          style: TextStyle(
                            color: _muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )
        else ...[
          if (exercise.perSide)
            const _PerSideHeader()
          else
            Row(
              children: [
                const SizedBox(
                  width: 70,
                  child: Text(
                    'Previous',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: _muted,
                    ),
                  ),
                ),
                const SizedBox(
                  width: 38,
                  child: Text(
                    'Set',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: _muted,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    _units(context).liftLabel,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: _muted,
                    ),
                  ),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Reps',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: _muted,
                    ),
                  ),
                ),
                SizedBox(width: 44),
              ],
            ),
          const SizedBox(height: 8),
          for (var index = 0; index < exercise.sets.length; index++) ...[
            _WorkoutSetRow(
              key: exercise.sets[index].rowKey,
              label: '${index + 1}',
              name: 'Set ${index + 1}',
              set: exercise.sets[index],
              perSide: exercise.perSide,
              repsHint: exercise.definition.targetReps,
              onChanged: onChanged,
              onRemove: () {
                exercise.sets.removeAt(index);
                onChanged();
              },
            ),
            for (final (dropIndex, drop) in exercise.sets[index].drops.indexed)
              _WorkoutSetRow(
                key: drop.rowKey,
                label: 'D',
                name: 'Set ${index + 1} drop ${dropIndex + 1}',
                set: drop,
                perSide: exercise.perSide,
                onChanged: onChanged,
                onRemove: () {
                  exercise.sets[index].drops.removeAt(dropIndex);
                  onChanged();
                },
              ),
            if (exercise.sets[index].partner case final partner?)
              _WorkoutSetRow(
                key: partner.rowKey,
                label: 'B',
                name: 'Set ${index + 1} ${exercise.superset?.name ?? ''}',
                set: partner,
                underPerSide: exercise.perSide,
                onChanged: onChanged,
                onRemove: () {
                  exercise.sets[index].partner = null;
                  onChanged();
                },
              ),
            _AddAfterSet(
              setNumber: index + 1,
              onSelected: (choice) => _addAfter(index, choice),
            ),
          ],
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: () {
              exercise.sets.add(exercise.newSet());
              onChanged();
            },
            icon: const Icon(CupertinoIcons.add),
            label: const Text('Add Set'),
            style: _outlined,
          ),
        ],
      ],
    ),
  );
}

/// Column labels for an exercise logged per side: Left and Right, each over
/// its weight and reps. Widths match _WorkoutSetRow's per-side layout.
class _PerSideHeader extends StatelessWidget {
  const _PerSideHeader();

  static const _style = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w800,
    color: _muted,
  );

  @override
  Widget build(BuildContext context) {
    Widget label(String text, {Color? color}) => Expanded(
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: color == null ? _style : _style.copyWith(color: color),
      ),
    );
    final lift = _units(context).liftLabel;
    return Column(
      children: [
        Row(
          children: [
            const SizedBox(width: 32),
            label('LEFT', color: _purple),
            const SizedBox(width: 12),
            label('RIGHT', color: _purple),
            const SizedBox(width: 40),
          ],
        ),
        const SizedBox(height: 2),
        Row(
          children: [
            const SizedBox(width: 32, child: Text('Set', style: _style)),
            label(lift),
            const SizedBox(width: 6),
            label('Reps'),
            const SizedBox(width: 12),
            label(lift),
            const SizedBox(width: 6),
            label('Reps'),
            const SizedBox(width: 40),
          ],
        ),
      ],
    );
  }
}

class _WorkoutSetRow extends StatelessWidget {
  const _WorkoutSetRow({
    super.key,
    required this.label,
    required this.name,
    required this.set,
    required this.onChanged,
    required this.onRemove,
    this.perSide = false,
    this.underPerSide = false,
    this.repsHint,
  });

  /// The set number, or D for a drop and B for a superset row.
  final String label;

  /// "Set 2", "Set 2 drop 1": what VoiceOver reads before each field.
  final String name;
  final _WorkoutSet set;

  /// Two columns, left and right, instead of one weight and reps.
  final bool perSide;

  /// A superset row under per-side sets: no Previous column, so its weight
  /// and reps line up with the per-side rows' edges.
  final bool underPerSide;

  /// The routine's target reps, shown until the user types their own.
  final String? repsHint;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  /// Red while the set is half filled in after Finish; the theme's otherwise.
  InputBorder? get _invalidBorder => set.invalid
      ? const OutlineInputBorder(
          borderSide: BorderSide(color: appleRed, width: 1.5),
        )
      : null;

  Widget _field({
    required String label,
    required String value,
    required bool isReps,
    required ValueChanged<String> onValue,
    String? hint,
  }) => Expanded(
    child: Semantics(
      label: label,
      child: TextFormField(
        initialValue: value,
        keyboardType: isReps
            ? TextInputType.number
            : const TextInputType.numberWithOptions(decimal: true),
        textInputAction: TextInputAction.done,
        textAlign: TextAlign.center,
        decoration: InputDecoration(
          isDense: true,
          border: const OutlineInputBorder(),
          enabledBorder: _invalidBorder,
          hintText: hint,
          hintStyle: const TextStyle(color: _muted),
        ),
        onChanged: (value) {
          onValue(value);
          set.invalid = false;
          if (isReps && value.isNotEmpty) set.loggedAt ??= DateTime.now();
          onChanged();
        },
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        onFieldSubmitted: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      ),
    ),
  );

  /// The set number, or a small D or B badge for a drop or superset row.
  Widget _number(double width) => SizedBox(
    width: width,
    child: int.tryParse(label) != null
        ? Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w800),
          )
        : Center(
            child: Container(
              width: 22,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _purple.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: _purple,
                ),
              ),
            ),
          ),
  );

  Widget _remove(double width) => SizedBox(
    width: width,
    child: IconButton(
      tooltip: 'Remove set',
      onPressed: onRemove,
      icon: const Icon(CupertinoIcons.xmark, color: _muted),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final units = _units(context);
    if (perSide) {
      // No room for a Previous column: last time shows as each field's hint.
      final previous = set.previous;
      WorkoutSetSide? last(WorkoutSetSide? side) =>
          side ??
          (previous == null
              ? null
              : (weightLbs: previous.weightLbs, reps: previous.reps));
      final lastLeft = last(previous?.left), lastRight = last(previous?.right);
      // Keyed per layout so a toggle never hands a field's text to another.
      return Row(
        key: const ValueKey('perSide'),
        children: [
          _number(32),
          _field(
            label: '$name left weight, ${units.liftLabel}',
            value: set.lbs,
            isReps: false,
            hint: lastLeft == null
                ? null
                : units.liftNumber(lastLeft.weightLbs),
            onValue: (value) => set.lbs = value,
          ),
          const SizedBox(width: 6),
          _field(
            label: '$name left reps',
            value: set.reps,
            isReps: true,
            hint: lastLeft?.reps.toString() ?? repsHint,
            onValue: (value) => set.reps = value,
          ),
          const SizedBox(width: 12),
          _field(
            label: '$name right weight, ${units.liftLabel}',
            value: set.lbsRight,
            isReps: false,
            hint: lastRight == null
                ? null
                : units.liftNumber(lastRight.weightLbs),
            onValue: (value) => set.lbsRight = value,
          ),
          const SizedBox(width: 6),
          _field(
            label: '$name right reps',
            value: set.repsRight,
            isReps: true,
            hint: lastRight?.reps.toString() ?? repsHint,
            onValue: (value) => set.repsRight = value,
          ),
          _remove(40),
        ],
      );
    }
    return Row(
      key: const ValueKey('together'),
      children: [
        if (underPerSide)
          _number(32)
        else ...[
          SizedBox(
            width: 70,
            child: Text(
              set.previous == null
                  ? '—'
                  : '${units.liftNumber(set.previous!.weightLbs)} × ${set.previous!.reps}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _muted, fontSize: 12),
            ),
          ),
          _number(38),
        ],
        _field(
          label: '$name weight, ${units.liftLabel}',
          value: set.lbs,
          isReps: false,
          onValue: (value) => set.lbs = value,
        ),
        const SizedBox(width: 8),
        _field(
          label: '$name reps',
          value: set.reps,
          isReps: true,
          hint: repsHint,
          onValue: (value) => set.reps = value,
        ),
        _remove(underPerSide ? 40 : 44),
      ],
    );
  }
}

/// The superset exercise, under the exercise's name: tap to change it, ✕
/// to remove it.
class _SupersetTag extends StatelessWidget {
  const _SupersetTag({
    required this.name,
    required this.onChange,
    required this.onRemove,
  });

  final String name;
  final VoidCallback onChange;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: _purple.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(99),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: InkWell(
            onTap: onChange,
            borderRadius: BorderRadius.circular(99),
            child: Semantics(
              button: true,
              label: 'Superset with $name. Change',
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 3, 2, 3),
                child: Text(
                  'Superset · $name',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: _purple,
                  ),
                ),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Remove superset',
          onPressed: onRemove,
          constraints: const BoxConstraints.tightFor(width: 28, height: 24),
          padding: EdgeInsets.zero,
          icon: const Icon(CupertinoIcons.xmark, size: 12, color: _purple),
        ),
      ],
    ),
  );
}

/// The line after a set, with a small + between its weight and reps for a
/// drop set or a superset from that set.
class _AddAfterSet extends StatelessWidget {
  const _AddAfterSet({required this.setNumber, required this.onSelected});

  final int setNumber;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 30,
    child: Stack(
      alignment: Alignment.center,
      children: [
        const Divider(height: 1),
        // The set row's Previous and Set columns, then the gap between its
        // two fields, then its ✕.
        Row(
          children: [
            const SizedBox(width: 108),
            Expanded(
              child: Center(
                child: IosPullDownMenu<String>(
                  tooltip: 'Add to set $setNumber',
                  onSelected: onSelected,
                  actions: const [
                    IosMenuAction(value: 'drop', label: 'Drop set'),
                    IosMenuAction(value: 'superset', label: 'Superset…'),
                  ],
                  child: SizedBox(
                    width: 44,
                    height: 30,
                    child: Center(
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: context.vivordoColors.card,
                          shape: BoxShape.circle,
                          border: Border.all(color: _purple, width: 1.3),
                        ),
                        child: const Icon(
                          CupertinoIcons.add,
                          size: 12,
                          color: _purple,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 44),
          ],
        ),
      ],
    ),
  );
}

List<WorkoutExerciseCatalogItem>? _librarySource;
List<_ExerciseDefinition>? _libraryCache;

/// The default exercises, mapped once per catalog load.
///
/// ExerciseCatalogService publishes one immutable list, so identity is a sound
/// cache key and the picker does not remap 1,128 entries on every build.
List<_ExerciseDefinition> get _exerciseLibrary {
  final source = ExerciseCatalogService.defaults;
  if (!identical(source, _librarySource)) {
    _librarySource = source;
    _libraryCache = source
        .map(
          (exercise) => _ExerciseDefinition(
            name: exercise.name,
            category: exercise.category,
          ),
        )
        .toList(growable: false);
  }
  return _libraryCache!;
}

class _AddExerciseScreen extends StatefulWidget {
  const _AddExerciseScreen({
    this.initiallySelected = const [],
    this.supersetFor,
  });

  final List<_ExerciseDefinition> initiallySelected;

  /// Picking one exercise to superset with this one, rather than adding
  /// exercises to the workout.
  final String? supersetFor;

  @override
  State<_AddExerciseScreen> createState() => _AddExerciseScreenState();
}

class _AddExerciseScreenState extends State<_AddExerciseScreen> {
  static const _filters = [
    'All',
    favouritesFilter,
    'Chest',
    'Back',
    'Shoulders',
    'Arms',
    'Legs',
    'Core',
    'Cardio',
    'Sports',
  ];

  late final Set<String> _selected;
  late final List<String> _selectedOrder;
  final List<_ExerciseDefinition> _customExercises = [];
  String _filter = 'All';
  String _search = '';
  final Set<String> _favourites = {};
  final Set<String> _savingFavourites = {};
  bool _favouritesLoaded = false;
  final String? _favouritesUid = FirebaseAuth.instance.currentUser?.uid;

  Future<void> _loadFavourites() async {
    try {
      if (_favouritesUid == null) return;
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(_favouritesUid)
          .get();
      if (!mounted) return;
      setState(() {
        _favourites.addAll(
          (doc.data()?['favouriteExercises'] as List? ?? [])
              .whereType<String>(),
        );
        _favouritesLoaded = true;
      });
    } catch (_) {
      if (!mounted) return;
      showToast(
        context,
        "Couldn't load favourites. Reopen Add exercise to try again.",
        kind: ToastKind.error,
      );
    }
  }

  Future<void> _toggleFavourite(_ExerciseDefinition exercise) async {
    final key = exerciseNameKey(exercise.name);
    if (!_favouritesLoaded ||
        _savingFavourites.contains(key) ||
        FirebaseAuth.instance.currentUser?.uid != _favouritesUid) {
      return;
    }
    final removing = _favourites.contains(key);
    setState(() {
      _savingFavourites.add(key);
      removing ? _favourites.remove(key) : _favourites.add(key);
    });
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(_favouritesUid)
          .update({
            'favouriteExercises': removing
                ? FieldValue.arrayRemove([key])
                : FieldValue.arrayUnion([key]),
          });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        removing ? _favourites.add(key) : _favourites.remove(key);
      });
      showToast(
        context,
        "Couldn't save the favourite. Try again.",
        kind: ToastKind.error,
      );
    } finally {
      if (mounted) setState(() => _savingFavourites.remove(key));
    }
  }

  @override
  void initState() {
    super.initState();
    _selected = widget.initiallySelected
        .map((exercise) => exercise.name)
        .toSet();
    _selectedOrder = widget.initiallySelected
        .map((exercise) => exercise.name)
        .toList();
    final libraryNames = _exerciseLibrary
        .map((exercise) => exerciseNameKey(exercise.name))
        .toSet();
    _customExercises.addAll(
      widget.initiallySelected
          .where(
            (exercise) =>
                !libraryNames.contains(exerciseNameKey(exercise.name)),
          )
          .map(
            (exercise) => _ExerciseDefinition(
              name: exercise.name,
              category: exercise.category,
              isCustom: true,
            ),
          ),
    );
    unawaited(_loadCustomExercises());
    unawaited(_loadFavourites());
  }

  Future<void> _loadCustomExercises() async {
    // Retries a failed prefetch (offline launch, cold cache) every time the
    // picker opens; idempotent and instant once the catalog has loaded.
    await ExerciseCatalogService.prefetch();
    final recovered = <WorkoutExerciseCatalogItem>[];
    try {
      final saved = await WorkoutService.loadCustomExercises();
      recovered.addAll(
        saved.map(
          (exercise) => (name: exercise.name, category: exercise.category),
        ),
      );
    } catch (_) {
      // Completed workout history below can still recover older exercises.
    }
    try {
      final workouts = await WorkoutService.loadRecent(limit: 100);
      recovered.addAll(
        workouts.expand(
          (workout) => workout.exercises.map(
            (exercise) => (name: exercise.name, category: exercise.category),
          ),
        ),
      );
    } catch (_) {
      // Keep the built-in and already loaded custom exercises available.
    }
    if (!mounted) return;

    final additions = customExerciseAdditions(
      catalogLoaded: ExerciseCatalogService.isLoaded,
      catalog: _exerciseLibrary.map(
        (exercise) => (name: exercise.name, category: exercise.category),
      ),
      known: _customExercises.map(
        (exercise) => (name: exercise.name, category: exercise.category),
      ),
      recovered: recovered,
    );
    if (additions.isEmpty) return;

    setState(
      () => _customExercises.addAll(
        additions.map(
          (exercise) => _ExerciseDefinition(
            name: exercise.name,
            category: exercise.category,
            isCustom: true,
          ),
        ),
      ),
    );
    for (final exercise in additions) {
      unawaited(
        WorkoutService.saveCustomExercise(
          name: exercise.name,
          category: exercise.category,
        ).catchError((_) {}),
      );
    }
  }

  PickerExercise _entry(_ExerciseDefinition exercise) => (
    name: exercise.name,
    category: exercise.category,
    isCustom: exercise.isCustom,
  );

  _ExerciseDefinition _definitionFor(PickerExercise entry) =>
      _ExerciseDefinition(
        name: entry.name,
        category: entry.category,
        isCustom: entry.isCustom,
      );

  ExercisePickerResults get _pickerResults => exercisePickerResults(
    search: _search,
    filter: _filter,
    catalog: _exerciseLibrary.map(_entry),
    custom: _customExercises.map(_entry),
    favourites: _favourites,
  );

  _ExercisePickerRow _pickerRow(_ExerciseDefinition exercise) {
    final key = exerciseNameKey(exercise.name);
    return _ExercisePickerRow(
      exercise: exercise,
      title: exercise.name,
      selected: _selected.contains(exercise.name),
      favourite: _favourites.contains(key),
      onFavourite: !_favouritesLoaded || _savingFavourites.contains(key)
          ? null
          : () => _toggleFavourite(exercise),
      onTap: () => _toggle(exercise),
    );
  }

  void _toggle(_ExerciseDefinition exercise) {
    setState(() {
      if (!_selected.contains(exercise.name)) {
        _select(exercise.name);
      } else {
        _selected.remove(exercise.name);
        _selectedOrder.remove(exercise.name);
      }
    });
  }

  void _select(String name) {
    // A superset takes one exercise.
    if (widget.supersetFor != null) {
      _selected.clear();
      _selectedOrder.clear();
    }
    // The active workout is ordered newest-first, so the last exercise the
    // user adds becomes both the top card and the Live Activity title.
    if (_selected.add(name)) _selectedOrder.insert(0, name);
  }

  /// For a superset: not the exercise itself, nor cardio or sports.
  bool _offered(_ExerciseDefinition exercise) =>
      widget.supersetFor == null ||
      (exercise.name != widget.supersetFor &&
          exercise.category != 'Cardio' &&
          exercise.category != 'Sports');

  void _finish() {
    final definitionsByName = {
      for (final exercise in [..._exerciseLibrary, ..._customExercises])
        exercise.name: exercise,
    };
    final selectedExercises = _selectedOrder
        .map((name) => definitionsByName[name])
        .whereType<_ExerciseDefinition>()
        .toList(growable: false);
    Navigator.pop(context, selectedExercises);
  }

  Future<void> _createExercise() async {
    // Not disposed: the sheet's field is still animating out.
    final name = TextEditingController();
    var category = 'Other';
    final created = await showAppleSheet<_ExerciseDefinition>(
      context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => AppleFormSheet(
          title: 'Create exercise',
          doneLabel: 'Create',
          onDone: () {
            if (name.text.trim().isEmpty) return;
            Navigator.pop(
              sheetContext,
              _ExerciseDefinition(
                name: name.text.trim(),
                category: category,
                isCustom: true,
              ),
            );
          },
          children: [
            AppleFormGroup(
              children: [
                AppleFormTextRow(
                  label: 'Name',
                  controller: name,
                  placeholder: 'e.g. Cable Fly',
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                ),
                AppleFormRow(
                  label: 'Muscle group',
                  trailing: IosPullDownMenu<String>(
                    tooltip: 'Muscle group',
                    actions: [
                      for (final value in [..._filters.skip(2), 'Other'])
                        IosMenuAction(
                          value: value,
                          label: value,
                          checked: value == category,
                        ),
                    ],
                    onSelected: (value) =>
                        setSheetState(() => category = value),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          category,
                          style: TextStyle(
                            fontSize: 16,
                            color: context.vivordoColors.textSecondary,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          CupertinoIcons.chevron_up_chevron_down,
                          size: 14,
                          color: context.vivordoColors.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (created == null || !mounted) return;
    _ExerciseDefinition? matchingExercise;
    for (final exercise in [..._exerciseLibrary, ..._customExercises]) {
      if (exerciseNameKey(exercise.name) == exerciseNameKey(created.name)) {
        matchingExercise = exercise;
        break;
      }
    }
    setState(() {
      if (matchingExercise == null) _customExercises.add(created);
      final selectedName = matchingExercise?.name ?? created.name;
      if (!_selected.contains(selectedName)) _select(selectedName);
    });
    try {
      await WorkoutService.saveCustomExercise(
        name: created.name,
        category: created.category,
      );
    } catch (_) {
      if (!mounted) return;
      showToast(
        context,
        "Exercise added, but it couldn't be saved for later.",
        kind: ToastKind.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final results = _pickerResults;
    final customResults = results.custom
        .map(_definitionFor)
        .where(_offered)
        .toList();
    final exercises = results.defaults
        .map(_definitionFor)
        .where(_offered)
        .toList();
    final noResults = customResults.isEmpty && exercises.isEmpty;

    return Scaffold(
      backgroundColor: context.vivordoColors.page,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
              child: Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  Expanded(
                    child: Text(
                      'Add Exercise',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: context.vivordoColors.textPrimary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _createExercise,
                    child: const Text('Create'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: TextField(
                decoration: InputDecoration(
                  hintText: 'Search exercises',
                  prefixIcon: const Icon(CupertinoIcons.search),
                  filled: true,
                  fillColor: context.vivordoColors.input,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20),
                    borderSide: BorderSide(color: context.vivordoColors.border),
                  ),
                ),
                onChanged: (value) => setState(() => _search = value),
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 42,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                scrollDirection: Axis.horizontal,
                itemCount: _filters.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final filter = _filters[index];
                  final selected = filter == _filter;
                  return ChoiceChip(
                    label: Text(filter),
                    selected: selected,
                    onSelected: (_) => setState(() => _filter = filter),
                    selectedColor: _purple,
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : _muted,
                      fontWeight: FontWeight.w700,
                    ),
                    showCheckmark: false,
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              // A single scrollable holds both sections. The custom section's
              // height is unbounded (it grows with however many exercises the
              // user has created), so it cannot be a sibling of a flex
              // (Expanded) child inside a plain Column without risking a
              // RenderFlex overflow; CustomScrollView lets it take whatever
              // height it needs and pushes the defaults section down instead.
              // SliverFillRemaining still gives the defaults list a bounded
              // viewport, so its ListView stays lazy over the full catalog.
              child: CustomScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  if (customResults.isNotEmpty) ...[
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 18),
                        child: _PickerSectionTitle('Your exercises'),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Container(
                        margin: const EdgeInsets.fromLTRB(18, 0, 18, 4),
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: context.vivordoColors.card,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: context.vivordoColors.border,
                          ),
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: customResults.length,
                          itemBuilder: (context, index) {
                            return _pickerRow(customResults[index]);
                          },
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, indent: 72),
                        ),
                      ),
                    ),
                  ],
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: _PickerSectionTitle(
                        _filter == favouritesFilter
                            ? 'Favourites'
                            : 'All exercises',
                      ),
                    ),
                  ),
                  if (noResults)
                    SliverFillRemaining(
                      child: Center(
                        child: Text(
                          _filter == favouritesFilter && _search.trim().isEmpty
                              ? 'Star exercises to add them to your favourites.'
                              : 'No exercises found.',
                        ),
                      ),
                    )
                  else
                    SliverFillRemaining(
                      child: Container(
                        margin: const EdgeInsets.fromLTRB(18, 0, 18, 20),
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: context.vivordoColors.card,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: context.vivordoColors.border,
                          ),
                        ),
                        child: ListView.separated(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          itemCount: exercises.length,
                          itemBuilder: (context, index) {
                            return _pickerRow(exercises[index]);
                          },
                          separatorBuilder: (_, _) =>
                              const Divider(height: 1, indent: 72),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          decoration: BoxDecoration(
            color: context.vivordoColors.card,
            border: Border(
              top: BorderSide(color: context.vivordoColors.border),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(switch (widget.supersetFor) {
                final name? when _selected.isNotEmpty =>
                  'Done after each $name set',
                _? => 'Pick an exercise to superset',
                null =>
                  '${_selected.length} ${_selected.length == 1 ? 'exercise' : 'exercises'} selected',
              }, style: const TextStyle(color: _muted)),
              const SizedBox(height: 10),
              FilledButton(
                onPressed: _selected.isEmpty ? null : _finish,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(54),
                  backgroundColor: _purple,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  widget.supersetFor == null
                      ? 'Add to Workout'
                      : 'Add Superset',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PickerSectionTitle extends StatelessWidget {
  const _PickerSectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 10, 6, 9),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        color: _muted,
      ),
    ),
  );
}

class _ExercisePickerRow extends StatelessWidget {
  const _ExercisePickerRow({
    required this.exercise,
    required this.title,
    required this.selected,
    required this.onTap,
    required this.favourite,
    required this.onFavourite,
  });

  final _ExerciseDefinition exercise;
  final String title;
  final bool selected;
  final VoidCallback onTap;
  final bool favourite;
  final VoidCallback? onFavourite;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? context.vivordoColors.cardMuted : Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            _ExerciseIcon(exercise: exercise),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: context.vivordoColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Text(
                        exercise.category,
                        style: const TextStyle(color: _muted),
                      ),
                      if (exercise.isCustom) ...[
                        const SizedBox(width: 8),
                        const _CustomExerciseBadge(),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: favourite
                  ? 'Remove from favourites'
                  : 'Add to favourites',
              onPressed: onFavourite,
              icon: Icon(
                favourite ? CupertinoIcons.star_fill : CupertinoIcons.star,
                color: favourite ? _purple : _muted,
              ),
            ),
            Icon(
              selected
                  ? CupertinoIcons.checkmark_circle_fill
                  : CupertinoIcons.circle,
              color: selected ? _purple : _muted,
            ),
          ],
        ),
      ),
    ),
  );
}

class _ExerciseIcon extends StatelessWidget {
  const _ExerciseIcon({required this.exercise});

  final _ExerciseDefinition exercise;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (exercise.category) {
      'Back' => (Icons.rowing_rounded, const Color(0xFF1478F2)),
      'Arms' => (Icons.fitness_center_rounded, const Color(0xFF22B879)),
      'Legs' => (Icons.directions_run_rounded, const Color(0xFFFF9500)),
      'Core' => (Icons.self_improvement_rounded, const Color(0xFFE94B9A)),
      'Cardio' => (Icons.directions_run_rounded, const Color(0xFFF43F5E)),
      'Sports' => (Icons.sports_basketball_rounded, const Color(0xFF2563EB)),
      'Shoulders' => (CupertinoIcons.person_fill, const Color(0xFF9B51E0)),
      _ => (Icons.fitness_center_rounded, _purple),
    };
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, color: color),
    );
  }
}

/// The last 30 days of activity rings, in a sheet with Done at the top.
class MonthlyRingsSheet extends StatelessWidget {
  const MonthlyRingsSheet({super.key});
  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const AppleGrabber(),
        SizedBox(
          height: 44,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Last 30 days',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: context.vivordoColors.textPrimary,
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  onPressed: () => Navigator.pop(context),
                  child: Text(
                    'Done',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: appleTint(context),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const Flexible(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 6, 16, 16),
            child: _ThirtyDayActivityRings(),
          ),
        ),
      ],
    ),
  );
}

class _ThirtyDayActivityRings extends StatefulWidget {
  const _ThirtyDayActivityRings();

  @override
  State<_ThirtyDayActivityRings> createState() =>
      _ThirtyDayActivityRingsState();
}

class _ThirtyDayActivityRingsState extends State<_ThirtyDayActivityRings> {
  /// A day the user tapped; null follows today, past midnight too.
  DateTime? _pickedDay;
  DateTime get _selectedDay => _pickedDay ?? DateUtils.dateOnly(DateTime.now());
  Timer? _midnight;

  @override
  void initState() {
    super.initState();
    _scheduleMidnight();
  }

  /// Rebuild at midnight (late, on resume, if the app was asleep) so the
  /// 30-day window and "Today's activity" move to the new day.
  void _scheduleMidnight() {
    _midnight = Timer(durationUntilNextLocalDay(DateTime.now()), () {
      if (!mounted) return;
      setState(() {});
      _scheduleMidnight();
    });
  }

  @override
  void dispose() {
    _midnight?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final today = DateUtils.dateOnly(DateTime.now());
    final firstDay = today.subtract(const Duration(days: 29));
    if (user == null) {
      return _buildContent(today, firstDay, const {}, const ActivityGoals());
    }

    final startKey = DateFormat('yyyy-MM-dd').format(firstDay);
    final endKey = DateFormat('yyyy-MM-dd').format(today);
    final stream = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('metrics_daily')
        .where(FieldPath.documentId, isGreaterThanOrEqualTo: startKey)
        .where(FieldPath.documentId, isLessThanOrEqualTo: endKey)
        .orderBy(FieldPath.documentId)
        .snapshots();

    return VisibleStreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: stream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: Text('Could not load activity history.')),
          );
        }
        final days = {
          for (final doc
              in snapshot.data?.docs ??
                  const <QueryDocumentSnapshot<Map<String, dynamic>>>[])
            doc.id: doc.data(),
        };
        return VisibleStreamBuilder<ActivityGoals>(
          stream: ActivityGoalsService.watch(),
          initialData: const ActivityGoals(),
          builder: (context, goalsSnapshot) => _buildContent(
            today,
            firstDay,
            days,
            goalsSnapshot.data ?? const ActivityGoals(),
          ),
        );
      },
    );
  }

  Widget _buildContent(
    DateTime today,
    DateTime firstDay,
    Map<String, Map<String, dynamic>> dataByDay,
    ActivityGoals goals,
  ) {
    final selectedKey = DateFormat('yyyy-MM-dd').format(_selectedDay);
    final selectedData = dataByDay[selectedKey];
    final selectedSteps = _metricSum(selectedData, 'steps');
    final selectedCalories = _metricSum(selectedData, 'active_calories');
    final selectedExercise = _metricSum(selectedData, 'exercise_time');
    final colors = context.vivordoColors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 6,
            mainAxisSpacing: 9,
            crossAxisSpacing: 7,
            childAspectRatio: .72,
          ),
          itemCount: 30,
          itemBuilder: (_, index) {
            final date = firstDay.add(Duration(days: index));
            final dayKey = DateFormat('yyyy-MM-dd').format(date);
            final data = dataByDay[dayKey];
            final steps = _metricSum(data, 'steps');
            final calories = _metricSum(data, 'active_calories');
            final exercise = _metricSum(data, 'exercise_time');
            final isToday = DateUtils.isSameDay(date, today);
            final isSelected = DateUtils.isSameDay(date, _selectedDay);
            final number = NumberFormat.decimalPattern();
            return Semantics(
              button: true,
              selected: isSelected,
              label:
                  '${DateFormat('MMM d').format(date)}: '
                  '${number.format(steps.round())} of ${number.format(goals.steps)} steps, '
                  '${number.format(calories.round())} of ${number.format(goals.activeCalories)} kcal, '
                  '${exercise.round()} of ${goals.exerciseMinutes} min',
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(
                  () => _pickedDay = DateUtils.isSameDay(date, today)
                      ? null
                      : date,
                ),
                child: ExcludeSemantics(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? _purple.withValues(alpha: .08)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isSelected ? _purple : Colors.transparent,
                        width: 1.4,
                      ),
                    ),
                    child: Column(
                      children: [
                        Expanded(
                          child: CustomPaint(
                            painter: ActivityRingsPainter(
                              move: (steps / goals.steps).clamp(0.0, 1.0),
                              exercise: (calories / goals.activeCalories).clamp(
                                0.0,
                                1.0,
                              ),
                              stand: (exercise / goals.exerciseMinutes).clamp(
                                0.0,
                                1.0,
                              ),
                              trackColor: colors.textPrimary.withValues(
                                alpha: .1,
                              ),
                            ),
                            child: const SizedBox.expand(),
                          ),
                        ),
                        Text(
                          isToday ? 'Today' : '${date.day}',
                          style: TextStyle(
                            fontSize: 11,
                            color: isSelected || isToday ? _purple : _muted,
                            fontWeight: isSelected || isToday
                                ? FontWeight.w800
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 18),
        AppleFormGroup(
          header: DateUtils.isSameDay(_selectedDay, today)
              ? "Today's activity"
              : DateFormat('MMMM d, y').format(_selectedDay),
          children: [
            AppleFormRow(
              leading: const _RingDot(_purple),
              label: 'Steps',
              value: NumberFormat.decimalPattern().format(
                selectedSteps.round(),
              ),
            ),
            AppleFormRow(
              leading: const _RingDot(Color(0xFFFB923C)),
              label: 'Active calories',
              value: '${_formatMetric(selectedCalories)} kcal',
            ),
            AppleFormRow(
              leading: const _RingDot(Color(0xFF34D399)),
              label: 'Exercise',
              value: '${_formatMetric(selectedExercise)} min',
            ),
          ],
        ),
      ],
    );
  }

  double _metricSum(Map<String, dynamic>? data, String key) {
    final metric = data?[key] as Map?;
    return (metric?['sum'] as num?)?.toDouble() ?? 0;
  }

  String _formatMetric(double value) =>
      value.toStringAsFixed(value % 1 == 0 ? 0 : 1);
}

class ActivityRingsPainter extends CustomPainter {
  static const ringColors = [_purple, Color(0xFFFB923C), Color(0xFF34D399)];

  final double move, exercise, stand;
  final Color moveColor, trackColor;
  const ActivityRingsPainter({
    required this.move,
    required this.exercise,
    required this.stand,
    this.moveColor = _purple,
    this.trackColor = const Color(0xFFECECF3),
  });
  @override
  void paint(Canvas c, Size s) {
    final center = Offset(s.width / 2, s.height / 2);
    final values = [move, exercise, stand];
    final colors = [moveColor, ringColors[1], ringColors[2]];
    for (var i = 0; i < 3; i++) {
      final radius = s.shortestSide / 2 - 5 - i * 9.0;
      final bg = Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6;
      final fg = Paint()
        ..color = colors[i]
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round;
      c.drawCircle(center, radius, bg);
      c.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        math.pi * 2 * values[i].clamp(0, 1),
        false,
        fg,
      );
    }
  }

  @override
  bool shouldRepaint(covariant ActivityRingsPainter old) =>
      old.move != move ||
      old.exercise != exercise ||
      old.stand != stand ||
      old.moveColor != moveColor ||
      old.trackColor != trackColor;
}

class ProgressRingPainter extends CustomPainter {
  final double progress;
  final Color color;
  const ProgressRingPainter({required this.progress, required this.color});
  @override
  void paint(Canvas c, Size s) {
    final center = Offset(s.width / 2, s.height / 2),
        r = s.shortestSide / 2 - 5;
    final bg = Paint()
      ..color = color.withValues(alpha: .18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7;
    final fg = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round;
    c.drawCircle(center, r, bg);
    c.drawArc(
      Rect.fromCircle(center: center, radius: r),
      -math.pi / 2,
      math.pi * 2 * progress,
      false,
      fg,
    );
  }

  @override
  bool shouldRepaint(covariant ProgressRingPainter old) =>
      old.progress != progress;
}

class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: context.vivordoColors.card,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: context.vivordoColors.border),
      boxShadow: [
        BoxShadow(
          color: context.vivordoColors.shadow,
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    ),
    child: child,
  );
}

class _PillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _PillButton({
    required this.icon,
    required this.label,
    this.color = _purple,
  });
  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: context.vivordoColors.card,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: context.vivordoColors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    ),
  );
}

class _RingDot extends StatelessWidget {
  const _RingDot(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 9,
    height: 9,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class _IconBox extends StatelessWidget {
  final IconData icon;
  final Color color;
  const _IconBox({required this.icon, required this.color});
  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .11),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Icon(icon, color: color, size: 18.5),
  );
}

class _StrengthRow extends StatelessWidget {
  final String label;
  final int value, goal;
  const _StrengthRow({
    required this.label,
    required this.value,
    required this.goal,
  });
  // A progress chart in fixed columns: grows only as far as chart labels.
  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.35,
    child: Row(
      children: [
        SizedBox(
          width: 78,
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
          ),
        ),
        Expanded(
          child: LinearProgressIndicator(
            value: (value / goal).clamp(0, 1),
            minHeight: 7,
            borderRadius: BorderRadius.circular(8),
            color: _purple,
            backgroundColor: context.vivordoColors.input,
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 68,
          child: Text(
            '$value / $goal sets',
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 11, color: _muted),
          ),
        ),
      ],
    ),
  );
}

class _ActivityStat extends StatelessWidget {
  final String value, label;
  const _ActivityStat({required this.value, required this.label});
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text(
        value,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 3),
      Text(label, style: const TextStyle(fontSize: 11, color: _muted)),
    ],
  );
}

class _GoalTile extends StatelessWidget {
  final String label, unit;
  final int value;
  final VoidCallback onEdit;
  const _GoalTile({
    required this.label,
    required this.value,
    required this.unit,
    required this.onEdit,
  });
  @override
  Widget build(BuildContext context) => _Card(
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  Text(
                    '${value.toString()} $unit',
                    style: const TextStyle(fontSize: 11, color: _muted),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: onEdit,
              style: TextButton.styleFrom(
                backgroundColor: context.vivordoColors.cardMuted,
                foregroundColor: _purple,
              ),
              child: const Text(
                'Edit',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        LinearProgressIndicator(
          value: .65,
          minHeight: 7,
          borderRadius: BorderRadius.circular(8),
          color: _purple,
          backgroundColor: context.vivordoColors.input,
        ),
      ],
    ),
  );
}

class _CustomExerciseBadge extends StatelessWidget {
  const _CustomExerciseBadge();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: _purple.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(6),
    ),
    child: const Text(
      'Custom',
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        color: _purple,
      ),
    ),
  );
}

/// The user's Settings → Units, rebuilding when they change.
Units _units(BuildContext context) => context.watch<ThemeController>().units;
