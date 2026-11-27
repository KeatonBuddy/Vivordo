import 'dart:async';
import '../widgets/app_tour.dart';
import '../widgets/chat_reveal.dart';
import '../widgets/contextual_insight_bar.dart';
import '../widgets/desk_mode.dart';
import '../widgets/duo_layout.dart';
import '../widgets/floating_chat.dart';
import '../widgets/launch_splash.dart';
import '../widgets/vivordo_robot.dart';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';
import 'home_screen.dart';
import 'scan_screen.dart';
import 'dashboard_screen.dart';
import 'assistant_screen.dart';
import 'heart_rate_detail_screen.dart';
import 'mood_detail_screen.dart';
import 'physical_health_screen.dart';
import 'sleep_detail_screen.dart';
import 'stress_detail_screen.dart';
import 'fitness_screen.dart';
import 'my_day_screen.dart';
import 'month_calendar_screen.dart';
import 'steps_detail_screen.dart';
import 'circle_screen.dart';
import 'invites_screen.dart';
import '../src/services/achievement_service.dart';
import '../src/services/analytics_service.dart';
import '../src/services/circle_profile_service.dart';
import '../src/services/day_record_service.dart';
import '../src/services/event_invite_service.dart';
import '../src/services/vo2_max_service.dart';
import '../src/services/reduce_transparency.dart';
import '../src/services/health_service.dart';
import '../theme/vivordo_theme.dart';

class MainNavigationScreen extends StatefulWidget {
  final int initialIndex;

  /// `tours` from the user document: which screen tours have been seen.
  final Map<String, dynamic>? seenTours;
  const MainNavigationScreen({
    super.key,
    this.initialIndex = 0,
    this.seenTours,
  });

  /// A tab asked for from outside the app (a widget link, a notification);
  /// 5 opens Vivordo AI, as [initialIndex] does. The open screen switches
  /// to it, or the next one to open starts on it. Switching keeps the app
  /// as it is; rebuilding it would replay the launch splash.
  static final requestedTab = ValueNotifier<int?>(null);

  /// A screen to open in [requestedTab]'s stack, by its app route name.
  static final requestedRoute = ValueNotifier<String?>(null);

  /// Shows [tab] in the running app: closes whatever is pushed over it, then
  /// opens [route] (one of [detailRoutes]) inside that tab.
  static void openTab(NavigatorState navigator, int tab, {String? route}) {
    navigator.popUntil((route) => route.isFirst);
    requestedRoute.value = route;
    // Re-requesting the same tab still has to run the listener.
    requestedTab.value = null;
    requestedTab.value = tab;
  }

  /// Screens that links (notifications, widgets) open inside a tab, so the
  /// tab bar stays below them.
  static final Map<String, WidgetBuilder> detailRoutes = {
    '/full-calendar': (_) => const MonthCalendarScreen(),
    '/wellness': (_) => const PhysicalHealthScreen(),
    '/stress': (_) => const StressDetailScreen(),
    '/sleep': (_) => const SleepDetailScreen(),
    '/heart-rate': (_) => const HeartRateDetailScreen(),
    '/steps': (_) => const StepsDetailScreen(),
    '/circle': (_) => const CircleScreen(),
    '/circle/challenges': (_) => const CircleScreen(initialTab: 1),
    '/invites': (_) => const InvitesScreen(),
  };

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  late int _selectedIndex;
  late bool _pandaHasBeenOpened;
  late final AnimationController _chatRevealController;
  late final AnimationController _fitnessPulseController;
  late final Animation<double> _chatRevealAnimation;
  // Each tab keeps its own stack, so a detail screen stays open in its tab
  // while another tab is shown, under a tab bar that never hides.
  final List<GlobalKey<NavigatorState>> _tabNavigatorKeys = List.generate(
    5,
    (_) => GlobalKey<NavigatorState>(),
  );
  late final List<_ContentNavigatorObserver> _tabObservers;
  // One per tab so tapping the open tab scrolls only that tab to the top.
  final List<ScrollController> _tabScrollControllers = List.generate(
    5,
    (_) => ScrollController(),
  );
  final _insights = ScreenInsightController();
  final _contextPrompt = ValueNotifier<ScreenInsight?>(null);
  // Asked from a screen's insight bar, the chat rises as a sheet over that
  // screen; the robot button (or expanding the sheet) shows the full thread.
  final _chatSheet = ValueNotifier<bool>(false);
  // The chat header's robot, which flies there from the button as it opens.
  final _chatRobotKey = GlobalKey();
  final _chatScreenKey = GlobalKey();
  // Where the robot-button chat is heading (0 shut, 1 open).
  double _chatTarget = 0;
  final _chatRobotHidden = ValueNotifier<bool>(false);
  Offset _chatRevealOrigin = Offset.zero;
  bool _chatOpen = false;
  bool _detailRouteOpen = false;
  bool _startupSplashMounted = true;

  /// The screen whose tour is running, if any.
  String? _tourScreen;
  bool _tourShowsChat = false;

  /// Tours already seen; null until known, and no tour starts until then
  /// (the user document can fail to load at launch, e.g. offline right
  /// after an install).
  Map<String, dynamic>? _seenTours;
  final GlobalKey _navBarKey = GlobalKey();
  final GlobalKey _chatLayerKey = GlobalKey();
  final GlobalKey _homeRightNowKey = GlobalKey();
  final GlobalKey _homeVitalsKey = GlobalKey();
  final GlobalKey _homeCircleKey = GlobalKey();
  final GlobalKey _homeYourDayKey = GlobalKey();
  final GlobalKey _homeInsightsKey = GlobalKey();
  final GlobalKey _myDayActionsKey = GlobalKey();
  final GlobalKey _myDayBriefKey = GlobalKey();
  final GlobalKey _myDayNowKey = GlobalKey();
  final GlobalKey _myDayPrioritiesKey = GlobalKey();
  final GlobalKey _myDayTimelineKey = GlobalKey();
  final GlobalKey _myDayTomorrowKey = GlobalKey();
  final GlobalKey _scanHelpKey = GlobalKey();
  final GlobalKey _scanStartKey = GlobalKey();
  final GlobalKey _scanHowKey = GlobalKey();
  final GlobalKey _fitnessActionsKey = GlobalKey();
  final GlobalKey _fitnessRingsKey = GlobalKey();
  final GlobalKey _fitnessButtonsKey = GlobalKey();
  final GlobalKey _fitnessWeekKey = GlobalKey();
  final GlobalKey _fitnessRecentKey = GlobalKey();
  final GlobalKey _fitnessBodyKey = GlobalKey();
  final GlobalKey _metricsCustomizeKey = GlobalKey();
  final GlobalKey _metricsPhysicalKey = GlobalKey();
  final GlobalKey _metricsKeyMetricsKey = GlobalKey();
  final GlobalKey _metricsInsightsKey = GlobalKey();
  Timer? _healthRefreshTimer;
  final List<Timer> _tabPreloadTimers = [];
  AchievementMonitor? _achievementMonitor;
  final Set<int> _loadedTabs = {};
  late final List<ValueNotifier<bool>> _tabActivity;
  late final ValueNotifier<bool> _homeStressReveal;
  late final List<Widget> _tabPages;
  late final AssistantScreen _persistentChatScreen;
  final Color primaryPurple = VivordoTheme.brand;
  LiquidGlassSettings? _cachedGlassSettings;
  bool? _cachedGlassSettingsIsDark;
  // How far the AI button has risen above the tab bar (0 to 1); the bar
  // widens into its space as it goes.
  final _insightLift = ValueNotifier<double>(0);

  /// The floating tab bar's size and its gap to the screen's sides and
  /// bottom, as in Apple's apps.
  static const double _navBarHeight = 62;
  static const double _navBarInset = 21;

  /// How far up from the bottom edge the floating tab bar reaches, plus a
  /// small gap: pushed screens keep their content above it.
  static const double _navBarClearance = _navBarInset + _navBarHeight + 8;

  /// Analytics screen name per tab index, aligned with the nav bar order.
  static const List<String> _screenNames = [
    'home',
    'my_day',
    'scan',
    'fitness',
    'metrics',
    'ai_chat',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    var startTab = widget.initialIndex;
    if (MainNavigationScreen.requestedTab.value case final tab?) {
      startTab = tab;
      MainNavigationScreen.requestedTab.value = null;
    }
    final startInChat = startTab == 5;
    _selectedIndex = startInChat ? 0 : startTab.clamp(0, 4);
    MainNavigationScreen.requestedTab.addListener(_openRequestedTab);
    _loadedTabs.add(_selectedIndex);
    if (widget.seenTours case final seen?) {
      _seenTours = {...seen};
    } else {
      unawaited(
        loadSeenTours().then((seen) {
          if (!mounted || seen == null) return;
          _seenTours = seen;
          if (!_startupSplashMounted) {
            _maybeStartTour(_screenNames[_selectedIndex]);
          }
        }),
      );
    }
    _tabActivity = List.generate(
      5,
      (index) => ValueNotifier<bool>(!startInChat && index == _selectedIndex),
    );
    _homeStressReveal = ValueNotifier<bool>(false);
    _tabObservers = List.generate(
      5,
      (_) => _ContentNavigatorObserver(_handleContentNavigationChanged),
    );
    _tabPages = List.generate(5, _buildCachedTabPage);
    _persistentChatScreen = AssistantScreen(
      // Keeps the chat's state when its wrapper changes (sheet or circle).
      key: _chatScreenKey,
      onClose: _closeChat,
      contextPrompt: _contextPrompt,
      onOpenScreen: _openFromAssistant,
      sheet: _chatSheet,
      onExpand: () => setState(() => _chatSheet.value = false),
      robotKey: _chatRobotKey,
      robotHidden: _chatRobotHidden,
    );
    _insights.onAsk = _askAbout;
    // A detail screen's one-tap fix: back to the tabs, then there.
    _insights.onOpen = (screen) {
      _popToRoot(_selectedIndex);
      unawaited(_openFromAssistant(screen));
    };
    _pandaHasBeenOpened = startInChat;
    _chatRevealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 480),
      reverseDuration: const Duration(milliseconds: 360),
    );
    _fitnessPulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 720),
    );
    FitnessWorkoutTimerState.isRunning.addListener(_syncFitnessPulse);
    _syncFitnessPulse();
    unawaited(FitnessWorkoutTimerState.restore());
    _chatRevealAnimation = CurvedAnimation(
      parent: _chatRevealController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _logScreenView(_selectedIndex);
    _refreshTodayFromHealth();
    // Yesterday too, in case the app was last opened before it ended.
    unawaited(DayRecordService.syncOnOpen());
    unawaited(EventInviteService.syncCopies());
    // Warms Circle's data so the tab opens filled; launch doesn't wait.
    unawaited(CircleProfileService.preload());
    _achievementMonitor = AchievementMonitor.start();
    ReduceTransparency.start();
    // HealthKit does not push new values into Firestore. Keep the shared data
    // source current for both Home and Dashboard while the app is in use.
    // A full sync walks every consented metric, so keep the interval long and
    // skip it while backgrounded — resuming triggers its own refresh below.
    _healthRefreshTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      _refreshTodayFromHealth();
    });
    if (startInChat) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openChat());
    }
    if (MainNavigationScreen.requestedRoute.value != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _openRequestedRoute(),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _finishLaunch());
    AppTour.replayRequested.addListener(_replayTour);
  }

  Future<void> _replayTour() async {
    if (!AppTour.replayRequested.value || !mounted) return;
    AppTour.replayRequested.value = false;
    _seenTours = {};
    unawaited(resetTours());
    for (var index = 0; index < _tabNavigatorKeys.length; index++) {
      _popToRoot(index);
    }
    await _closeChat();
    // The route observer clears the detail flag after this frame.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    _selectTab(0);
    _maybeStartTour('home');
  }

  /// Starts [screen]'s tour if it has one, hasn't been seen, and nothing
  /// else needs the screen right now.
  void _maybeStartTour(String screen) {
    if (DuoPose.of(context) != DuoPose.none ||
        _tourScreen != null ||
        _chatOpen ||
        _detailRouteOpen ||
        FitnessWorkoutTimerState.isRunning.value ||
        _seenTours == null ||
        !needsTour(_seenTours, screen) ||
        !_tourScripts.containsKey(screen)) {
      return;
    }
    setState(() => _tourScreen = screen);
  }

  void _finishTour() {
    final screen = _tourScreen;
    if (screen == null) return;
    (_seenTours ??= {})[screen] = kTourVersion;
    setState(() {
      _tourScreen = null;
      _tourShowsChat = false;
    });
    unawaited(markTourSeen(screen));
  }

  /// One short tour per screen, run the first time that screen is shown.
  /// Steps spotlight widgets through keys passed into the screen.
  late final Map<String, List<TourStep>> _tourScripts = {
    'home': [
      const TourStep(
        "Hi, I'm Vivordo AI. Let me show you around Home. It takes about "
        'thirty seconds.',
      ),
      TourStep(
        'This is your stress right now. It updates whenever new information '
        'comes in, and tapping it opens the full picture.',
        target: _homeRightNowKey,
      ),
      TourStep(
        "Last night's sleep, your latest heart rate and today's mood. Tap "
        'any of them for more.',
        target: _homeVitalsKey,
      ),
      TourStep(
        'Circle is your friends. Share progress, cheer each other on and '
        'take on challenges together.',
        target: _homeCircleKey,
      ),
      TourStep(
        'Your Day reads your calendar against your energy and shows where '
        'the day will push you. Open My Day for the full plan.',
        target: _homeYourDayKey,
      ),
      TourStep(
        'Insights are the small things I notice in your sleep, heart rate '
        'and schedule. They change as the day goes on.',
        target: _homeInsightsKey,
      ),
      TourStep(
        'Everything else lives down here: My Day, Scan, Fitness and Metrics.',
        target: _navBarKey,
      ),
      TourStep(
        "And I'm right here. I'll leave notes as I spot things, and you can "
        'ask me anything.',
        target: _chatLayerKey,
        // The layer spans the screen; the button is its right end.
        crop: (layer) =>
            Rect.fromLTWH(layer.right - 64, layer.bottom - 64, 64, 64),
        pose: RobotPose.celebrate,
      ),
    ],
    // Order follows the page top to bottom: My Day is a lazy list, so a
    // section scrolled far off screen has no widget to point at.
    'my_day': [
      const TourStep(
        'This is My Day: your calendar and priorities, planned around your '
        'energy.',
      ),
      TourStep(
        'The book is your journal, and the calendar opens the month view.',
        target: _myDayActionsKey,
      ),
      TourStep(
        "Your daily brief: how today has gone, and tomorrow's Demand "
        'against your Capacity.',
        target: _myDayBriefKey,
      ),
      TourStep(
        "Now is what's happening at the moment, and what's up next.",
        target: _myDayNowKey,
      ),
      TourStep(
        'Priorities are the few things you want done today. Add one and '
        'plan it into a slot.',
        target: _myDayPrioritiesKey,
      ),
      TourStep(
        "Today's timeline lays out your events. The plus adds one straight "
        'to your calendar.',
        target: _myDayTimelineKey,
      ),
      TourStep(
        "Tomorrow's preview shows what's already planned, so you can "
        'lighten it the evening before.',
        target: _myDayTomorrowKey,
        pose: RobotPose.celebrate,
      ),
    ],
    'scan': [
      const TourStep(
        'This is the Scan. Fifteen seconds with a fingertip on the camera '
        'gives me your heart rate.',
      ),
      TourStep(
        'The question mark replays the fingertip tutorial whenever you need '
        'it.',
        target: _scanHelpKey,
      ),
      TourStep(
        'Tap Start Scan, cover the rear camera and flash with your '
        "fingertip, and hold still until it's done.",
        target: _scanStartKey,
      ),
      TourStep(
        'How it works walks through the four steps, and the tips below help '
        'you get a clean reading.',
        target: _scanHowKey,
        pose: RobotPose.celebrate,
      ),
    ],
    'fitness': [
      const TourStep(
        'This is Fitness: your activity, workouts and body in one place.',
      ),
      TourStep(
        'Your workout streak, and the target icon sets your activity and '
        'strength goals.',
        target: _fitnessActionsKey,
      ),
      TourStep(
        "Today's rings: steps, calories and exercise minutes against your "
        'goals. Tap them for the month.',
        target: _fitnessRingsKey,
      ),
      TourStep(
        "Start a workout with a live timer, or log something you've already "
        'done.',
        target: _fitnessButtonsKey,
      ),
      TourStep(
        'This week counts your workouts and active days, alongside your '
        'strength goals.',
        target: _fitnessWeekKey,
      ),
      TourStep(
        "Recent is everything you've logged. See all opens the full history.",
        target: _fitnessRecentKey,
      ),
      TourStep(
        'Body keeps your weight, BMI and body fat up to date.',
        target: _fitnessBodyKey,
        pose: RobotPose.celebrate,
      ),
    ],
    'metrics': [
      const TourStep(
        'This is Metrics: every measurement I track, with a detail screen '
        'behind each one.',
      ),
      TourStep(
        'Customize picks which metrics show here and in what order.',
        target: _metricsCustomizeKey,
      ),
      TourStep(
        'Physical Health sums up the last four weeks of activity, strength, '
        'cardio fitness and sleep. Tap it for the breakdown.',
        target: _metricsPhysicalKey,
      ),
      TourStep(
        'Key metrics are your trends at a glance. Tap any tile to go deeper.',
        target: _metricsKeyMetricsKey,
      ),
      TourStep(
        'Insights compare your steps and stress over the week.',
        target: _metricsInsightsKey,
        pose: RobotPose.celebrate,
      ),
    ],
  };

  void _refreshTodayFromHealth() {
    if (FirebaseAuth.instance.currentUser == null) return;
    HealthService().syncToday().catchError((Object error) {
      debugPrint('MainNavigation: Apple Health refresh failed: $error');
    });
    // Apple Watch VO₂ max for Physical Health (throttled inside).
    unawaited(Vo2MaxService.sync());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshTodayFromHealth();
      _achievementMonitor?.scheduleNow();
      unawaited(DayRecordService.syncOnOpen());
      unawaited(EventInviteService.syncCopies());
    }
  }

  @override
  void dispose() {
    MainNavigationScreen.requestedTab.removeListener(_openRequestedTab);
    _healthRefreshTimer?.cancel();
    unawaited(_achievementMonitor?.dispose() ?? Future<void>.value());
    for (final timer in _tabPreloadTimers) {
      timer.cancel();
    }
    _chatRevealController.dispose();
    for (final controller in _tabScrollControllers) {
      controller.dispose();
    }
    AppTour.replayRequested.removeListener(_replayTour);
    FitnessWorkoutTimerState.isRunning.removeListener(_syncFitnessPulse);
    _fitnessPulseController.dispose();
    for (final activity in _tabActivity) {
      activity.dispose();
    }
    _homeStressReveal.dispose();
    _insightLift.dispose();
    _insights.dispose();
    _contextPrompt.dispose();
    _chatSheet.dispose();
    _chatRobotHidden.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Widget _buildCachedTabPage(int index) {
    return KeyedSubtree(
      key: ValueKey('main-tab-$index'),
      child: ValueListenableBuilder<bool>(
        valueListenable: _tabActivity[index],
        builder: (context, isActive, _) {
          final page = switch (index) {
            0 => ValueListenableBuilder<bool>(
              valueListenable: _homeStressReveal,
              builder: (context, revealStress, _) => HomeScreen(
                rightNowKey: _homeRightNowKey,
                vitalsKey: _homeVitalsKey,
                circleKey: _homeCircleKey,
                yourDayKey: _homeYourDayKey,
                insightsKey: _homeInsightsKey,
                isActive: isActive,
                onScanTap: _openScan,
                onFitnessTap: () => _selectTab(3),
                onMyDayTap: () => _selectTab(1),
                revealStress: revealStress,
              ),
            ),
            1 => MyDayScreen(
              actionsKey: _myDayActionsKey,
              briefKey: _myDayBriefKey,
              nowKey: _myDayNowKey,
              prioritiesKey: _myDayPrioritiesKey,
              timelineKey: _myDayTimelineKey,
              tomorrowKey: _myDayTomorrowKey,
            ),
            2 => ScanScreen(
              isActive: isActive,
              onBackToHome: () => _selectTab(0),
              helpKey: _scanHelpKey,
              startKey: _scanStartKey,
              howItWorksKey: _scanHowKey,
            ),
            3 => FitnessScreen(
              isActive: isActive,
              actionsKey: _fitnessActionsKey,
              ringsKey: _fitnessRingsKey,
              buttonsKey: _fitnessButtonsKey,
              weekKey: _fitnessWeekKey,
              recentKey: _fitnessRecentKey,
              bodyKey: _fitnessBodyKey,
            ),
            4 => DashboardScreen(
              isActive: isActive,
              onScanTap: _openScan,
              customizeKey: _metricsCustomizeKey,
              physicalHealthKey: _metricsPhysicalKey,
              keyMetricsKey: _metricsKeyMetricsKey,
              insightsKey: _metricsInsightsKey,
            ),
            _ => const SizedBox.shrink(),
          };
          return TickerMode(enabled: isActive, child: page);
        },
      ),
    );
  }

  void _syncFitnessPulse() {
    if (FitnessWorkoutTimerState.isRunning.value) {
      if (!_fitnessPulseController.isAnimating) {
        _fitnessPulseController.repeat(reverse: true);
      }
    } else {
      _fitnessPulseController.stop();
      _fitnessPulseController.value = 0;
    }
    if (mounted) setState(() {});
  }

  Future<void> _openRequestedTab() async {
    final tab = MainNavigationScreen.requestedTab.value;
    if (tab == null) return;
    MainNavigationScreen.requestedTab.value = null;
    if (tab == 5) {
      _openChat();
      return;
    }
    // Back to the tab itself, as a fresh screen would open.
    _popToRoot(tab);
    if (_chatOpen) await _closeChat();
    if (!mounted) return;
    _selectTab(tab);
    await WidgetsBinding.instance.endOfFrame;
    _openRequestedRoute();
  }

  /// Opens a linked screen ([MainNavigationScreen.requestedRoute]) in the
  /// selected tab.
  void _openRequestedRoute() {
    final route = MainNavigationScreen.requestedRoute.value;
    if (route == null || !mounted) return;
    MainNavigationScreen.requestedRoute.value = null;
    unawaited(_tabNavigatorKeys[_selectedIndex].currentState?.pushNamed(route));
  }

  bool _tabHasDetail(int index) =>
      _tabNavigatorKeys[index].currentState?.canPop() ?? false;

  void _popToRoot(int index) =>
      _tabNavigatorKeys[index].currentState?.popUntil((route) => route.isFirst);

  /// Tapping the tab that's already open: back to its main screen, or, when
  /// already there, to the top of it, as iOS tab bars do.
  void _reselectTab(int index) {
    if (_tabHasDetail(index)) {
      _popToRoot(index);
      return;
    }
    final controller = _tabScrollControllers[index];
    if (!controller.hasClients) return;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    for (final position in controller.positions) {
      if (reduceMotion) {
        position.jumpTo(0);
      } else {
        unawaited(
          position.animateTo(
            0,
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }
  }

  /// Switches to [index] and records the screen view. All tab changes route
  /// through here so analytics stay in sync with what's on screen.
  void _selectTab(int index) {
    if (index < 0 || index >= _tabPages.length) return;
    if (index == _selectedIndex) return;
    final previousIndex = _selectedIndex;
    _logScreenView(index);
    _tabActivity[previousIndex].value = false;
    _tabActivity[index].value = !_chatCoversTab && !_tabHasDetail(index);
    setState(() {
      _loadedTabs.add(index);
      _selectedIndex = index;
      _detailRouteOpen = _tabHasDetail(index);
    });
    _insights.select(_tabObservers[index].topRoute, _screenNames[index]);
    if (!_startupSplashMounted) _maybeStartTour(_screenNames[index]);
  }

  // Launch tuning: how long the selected tab gets to paint its saved data
  // before the splash lifts, then when the other tabs start mounting. They
  // mount after the splash so their build work never holds it up.
  static const _firstDataGrace = Duration(milliseconds: 250);
  static const _preloadStart = Duration(milliseconds: 600);
  static const _preloadGap = Duration(milliseconds: 200);

  void _finishLaunch() {
    _tabPreloadTimers.add(
      Timer(_firstDataGrace, () async {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        _homeStressReveal.value = true;
        setState(() => _startupSplashMounted = false);
        _maybeStartTour(_screenNames[_selectedIndex]);
        var delay = _preloadStart;
        for (var index = 0; index < _tabPages.length; index++) {
          if (_loadedTabs.contains(index)) continue;
          _tabPreloadTimers.add(
            Timer(delay, () {
              if (!mounted || _loadedTabs.contains(index)) return;
              setState(() => _loadedTabs.add(index));
            }),
          );
          delay += _preloadGap;
        }
        // On an iPhone Duo the chat is mounted ahead of its first open as
        // well, once the tabs are: mounted during the morph out of the
        // robot, it made that first open jump straight to the window. It
        // sits shut and unseen, exactly as it does after being closed.
        _tabPreloadTimers.add(
          Timer(delay, () {
            if (!mounted ||
                _pandaHasBeenOpened ||
                DuoPose.of(context) == DuoPose.none) {
              return;
            }
            setState(() => _pandaHasBeenOpened = true);
          }),
        );
      }),
    );
  }

  /// Opens Panda chat, growing it out of [from] (the robot button that was
  /// tapped) or, when opened another way, out of the button's usual corner.
  /// Vivordo AI as a sheet over the current screen, about [insight].
  void _askAbout(ScreenInsight? insight) {
    _contextPrompt.value = insight;
    _openChat(sheet: true);
  }

  /// On an unfolded iPhone Duo the chat floats above the screen, which
  /// stays in use behind it.
  bool get _chatFloats => DuoPose.of(context).twoPane;
  bool get _chatCoversTab => _chatOpen && !_chatFloats;

  void _openChat({BuildContext? from, bool sheet = false}) {
    if (_chatOpen) return;
    final bubbleBox = from?.findRenderObject() as RenderBox?;
    final origin = bubbleBox == null
        ? Offset(
            MediaQuery.sizeOf(context).width - 64,
            MediaQuery.sizeOf(context).height - 150,
          )
        : bubbleBox.localToGlobal(bubbleBox.size.center(Offset.zero));
    if (!_chatFloats) _tabActivity[_selectedIndex].value = false;
    setState(() {
      _chatRevealOrigin = origin;
      _chatSheet.value = sheet;
      _pandaHasBeenOpened = true;
      _chatOpen = true;
    });
    _logScreenView(5);
    if (sheet) {
      _chatRevealController.forward(from: 0);
    } else {
      unawaited(_settleChat(1));
    }
  }

  static final _floatingChatSpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 60,
    ratio: 1,
  );

  /// Springs the robot-button chat open (1) or shut (0), carrying on from a
  /// drag's [velocity] (progress per second). Reduce Motion fades instead.
  Future<void> _settleChat(double target, [double velocity = 0]) {
    _chatTarget = target;
    if (MediaQuery.disableAnimationsOf(context)) {
      return _chatRevealController.animateTo(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.linear,
      );
    }
    return _chatRevealController.animateWith(
      SpringSimulation(
        // The floating box opens more slowly, so its morph out of the
        // robot can be followed. Closing it, and the full-screen reveal
        // both ways, keep the quicker spring.
        _chatFloats && target == 1 ? _floatingChatSpring : chatRevealSpring,
        _chatRevealController.value,
        target,
        velocity,
      ),
    );
  }

  /// How much of the screen the chat covers (0 to 1), for the tab bar and
  /// AI button: the robot-button chat's circle as it grows or shrinks, or
  /// all of it while the sheet is up.
  double _chatCover() {
    if (!_chatOpen) return 0;
    if (_chatSheet.value) return 1;
    return _chatRevealController.value.clamp(0.0, 1.0);
  }

  void _dragChat(double dy) {
    _chatTarget = -1; // following the finger
    _chatRevealController.value =
        _chatRevealController.value - dy / CircleChatReveal.dragDistance;
  }

  /// Let go of a header drag: a flick or a long pull closes, else it opens.
  void _releaseChat(double dyPerSecond) {
    final velocity = -dyPerSecond / CircleChatReveal.dragDistance;
    if (dyPerSecond > 450 || _chatRevealController.value < .7) {
      unawaited(_closeChat(velocity));
    } else {
      unawaited(_settleChat(1, velocity));
    }
  }

  /// A source chip or chart in Vivordo AI: close the chat and show where
  /// that data lives.
  Future<void> _openFromAssistant(String screen) async {
    await _closeChat();
    if (!mounted) return;
    final detail = switch (screen) {
      'sleep' => const SleepDetailScreen(),
      'heart' => const HeartRateDetailScreen(),
      'stress' => const StressDetailScreen(),
      'mood' => const MoodDetailScreen(),
      'physical_health' => const PhysicalHealthScreen(),
      _ => null,
    };
    if (detail != null) {
      _tabNavigatorKeys[_selectedIndex].currentState?.push(
        MaterialPageRoute<void>(builder: (_) => detail),
      );
      return;
    }
    _selectTab(switch (screen) {
      'my_day' => 1,
      'fitness' || 'body' => 3,
      _ => 4,
    });
  }

  Future<void> _closeChat([double velocity = 0]) async {
    if (!_chatOpen) return;
    if (_chatSheet.value) {
      await _chatRevealController.reverse();
    } else {
      await _settleChat(0, velocity);
      if (_chatTarget != 0) return; // reopened meanwhile
      _chatRevealController.value = 0;
    }
    if (mounted) {
      setState(() => _chatOpen = false);
      _tabActivity[_selectedIndex].value = !_detailRouteOpen;
    }
  }

  void _handleContentNavigationChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final detailOpen = _tabHasDetail(_selectedIndex);
      _tabActivity[_selectedIndex].value = !detailOpen && !_chatCoversTab;
      _insights.select(
        _tabObservers[_selectedIndex].topRoute,
        _screenNames[_selectedIndex],
      );
      if (detailOpen != _detailRouteOpen) {
        setState(() => _detailRouteOpen = detailOpen);
      }
    });
  }

  void _logScreenView(int index) {
    if (index >= 0 && index < _screenNames.length) {
      AnalyticsService().logScreenView(_screenNames[index]);
    }
  }

  void _openScan() => _selectTab(2);

  @override
  Widget build(BuildContext context) {
    final detailRouteVisible = _detailRouteOpen;
    // Read here, above the Scaffold: its body sees a zero bottom inset
    // because the Scaffold already resizes for the keyboard.
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    // The assistant would otherwise sit on top of text fields' send buttons.
    // During the tour the robot has left its button; it is back for the
    // final step, which points at it.
    final hideForScreen =
        keyboardOpen || (_tourScreen != null && !_tourShowsChat);
    final hideAssistant = _chatOpen || hideForScreen;
    // iOS hides the tab bar behind the keyboard.
    final showNavBar = !keyboardOpen;
    // On iPhone Duo the tab bar is a strip on the trailing edge, as iOS 27.1
    // places its own, and the tabs keep clear of it instead of the bottom.
    DuoUnfold.track(DuoPose.of(context));
    final rail = DuoPose.of(context).trailingTabBar;
    // Unfolded, Vivordo AI is a box above both panes, not a full screen.
    final floating = DuoPose.of(context).twoPane;
    // The closed Duo's status items share that trailing strip and already
    // sit in the safe area, so the tabs keep clear of whichever is wider,
    // not both.
    final railClearance = math.max(
      _navBarClearance,
      MediaQuery.paddingOf(context).right,
    );
    // The Vivordo AI button. On a Duo it stands in the rail under the tabs,
    // without the insight pull-out.
    final assistantLayer = IgnorePointer(
      key: _chatLayerKey,
      ignoring: hideAssistant,
      child: AnimatedOpacity(
        opacity: hideForScreen ? 0 : 1,
        duration: const Duration(milliseconds: 140),
        child: AnimatedBuilder(
          animation: _chatRevealController,
          // Back as the circle shrinks into it, not after.
          builder: (context, layer) => Opacity(
            opacity: 1 - (_chatCover() * 5).clamp(0.0, 1.0),
            child: layer,
          ),
          child: AnimatedBuilder(
            animation: Listenable.merge([
              _insights,
              FitnessWorkoutTimerState.isRunning,
            ]),
            builder: (context, _) => ContextualInsightBar(
              insight: rail ? null : _insights.current,
              suppressed:
                  hideAssistant || FitnessWorkoutTimerState.isRunning.value,
              button: (context, waves, cheers) =>
                  _buildChatButton(waves, cheers),
              onButtonTap: (from) => _openChat(from: from),
              lift: _insightLift,
              onAsk: (_) => _askAbout(_insights.current),
            ),
          ),
        ),
      ),
    );
    final theme = Theme.of(context);
    // Screens pushed in a tab end above the floating tab bar; the tab pages
    // themselves already leave room for it.
    final tabTheme = theme.copyWith(
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {
          for (final platform in TargetPlatform.values)
            platform: _AboveTabBarTransitions(
              base: theme.pageTransitionsTheme,
              bottom: showNavBar && !rail ? _navBarClearance : 0,
              background: theme.scaffoldBackgroundColor,
            ),
        },
      ),
    );
    final tabs = IndexedStack(
      index: _selectedIndex,
      children: List.generate(
        _tabPages.length,
        (index) => _loadedTabs.contains(index)
            ? TickerMode(
                enabled: index == _selectedIndex,
                child: Theme(
                  data: tabTheme,
                  child: Navigator(
                    key: _tabNavigatorKeys[index],
                    observers: [_tabObservers[index]],
                    pages: [
                      MaterialPage<void>(
                        name: 'tab-$index',
                        key: ValueKey('main-tab-page-$index'),
                        child: PrimaryScrollController(
                          controller: _tabScrollControllers[index],
                          child: _tabPages[index],
                        ),
                      ),
                    ],
                    onDidRemovePage: (_) {},
                    onGenerateRoute: (settings) => switch (MainNavigationScreen
                        .detailRoutes[settings.name]) {
                      final builder? => MaterialPageRoute<void>(
                        settings: settings,
                        builder: builder,
                      ),
                      null => null,
                    },
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    );

    return PopScope(
      canPop: !_chatOpen && !detailRouteVisible,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_chatOpen) {
          _closeChat();
        } else if (detailRouteVisible) {
          _tabNavigatorKeys[_selectedIndex].currentState?.maybePop(result);
        }
      },
      child: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _chatRevealController,
                // Behind the robot-button chat, the screen sinks back a little.
                builder: (context, child) {
                  final p =
                      _chatOpen &&
                          !floating &&
                          !_chatSheet.value &&
                          !MediaQuery.disableAnimationsOf(context)
                      ? _chatRevealController.value.clamp(0.0, 1.0)
                      : 0.0;
                  if (p == 0) return child!;
                  return ColorFiltered(
                    colorFilter: ColorFilter.mode(
                      Colors.black.withValues(alpha: .25 * p),
                      BlendMode.srcATop,
                    ),
                    child: Transform.translate(
                      offset: Offset(0, 8 * p),
                      child: Transform.scale(
                        scale: 1 - .05 * p,
                        alignment: Alignment.topCenter,
                        child: child,
                      ),
                    ),
                  );
                },
                child: MediaQuery.removePadding(
                  context: context,
                  removeRight: rail,
                  child: Padding(
                    padding: EdgeInsets.only(right: rail ? railClearance : 0),
                    child: RepaintBoundary(
                      child: ScreenInsightScope(
                        controller: _insights,
                        child: tabs,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (rail)
              Positioned(
                key: const ValueKey('ai-chat-bubble-layer'),
                top: 0,
                bottom: 0,
                right: _navBarInset,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showNavBar) _buildFloatingNavBar(vertical: true),
                      const SizedBox(height: 12),
                      SizedBox.square(
                        dimension: ContextualInsightBar.buttonSize,
                        child: assistantLayer,
                      ),
                    ],
                  ),
                ),
              ),
            // A scroll-edge fade: the bar is glass, and text passing right
            // behind and beside it read as clutter. The Duo's rail sits
            // beside the content, so it needs none.
            if (showNavBar && !rail)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: _navBarClearance + 26,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          context.vivordoColors.page.withValues(alpha: 0),
                          context.vivordoColors.page.withValues(alpha: .9),
                        ],
                        stops: const [0, .6],
                      ),
                    ),
                  ),
                ),
              ),
            if (showNavBar && !rail)
              AnimatedBuilder(
                animation: Listenable.merge([
                  _insightLift,
                  _chatRevealController,
                ]),
                builder: (context, bar) => Positioned(
                  bottom: _navBarInset,
                  left: _navBarInset,
                  // Leaves room for the AI button beside it, and takes that
                  // room back while the button is raised or hidden; with the
                  // chat it moves in step, so the robot has room as it lands.
                  right:
                      _navBarInset +
                      (1 - (hideForScreen ? 1 : _chatCover())) *
                          (1 - _insightLift.value) *
                          (ContextualInsightBar.buttonSize + 8),
                  child: bar!,
                ),
                child: _buildFloatingNavBar(),
              ),
            if (!rail)
              Positioned(
                key: const ValueKey('ai-chat-bubble-layer'),
                right: _navBarInset,
                left: _navBarInset,
                bottom: _navBarInset,
                child: assistantLayer,
              ),
            if (_pandaHasBeenOpened &&
                _chatOpen &&
                _chatSheet.value &&
                !floating)
              Positioned.fill(
                child: GestureDetector(
                  onTap: _closeChat,
                  child: FadeTransition(
                    opacity: _chatRevealAnimation,
                    child: const ColoredBox(color: Colors.black38),
                  ),
                ),
              ),
            if (_pandaHasBeenOpened && floating)
              FloatingChat(
                reveal: _chatRevealController,
                open: _chatOpen,
                rail: railClearance,
                origin: _chatRevealOrigin,
                keyboard: MediaQuery.viewInsetsOf(context).bottom,
                child: _persistentChatScreen,
              )
            else if (_pandaHasBeenOpened)
              AnimatedPositioned(
                key: const ValueKey('persistent-ai-chat-layer'),
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutCubic,
                left: 0,
                right: 0,
                bottom: 0,
                top: _chatSheet.value
                    ? MediaQuery.sizeOf(context).height * .24
                    : 0,
                child: TickerMode(
                  enabled: _chatOpen,
                  child: IgnorePointer(
                    ignoring: !_chatOpen,
                    child: AnimatedBuilder(
                      animation: _chatRevealAnimation,
                      // Reuse one mounted chat instance so closing never
                      // resets the current conversation. Sheet or full, the
                      // widgets above it stay the same, or its state is lost.
                      child: _persistentChatScreen,
                      builder: (context, child) => FractionalTranslation(
                        translation: Offset(
                          0,
                          _chatSheet.value ? 1 - _chatRevealAnimation.value : 0,
                        ),
                        child: _chatSheet.value
                            ? ClipPath(
                                clipper: const _SheetClipper(),
                                child: child,
                              )
                            : CircleChatReveal(
                                progress: _chatRevealController,
                                origin: _chatRevealOrigin,
                                robotKey: _chatRobotKey,
                                robotHidden: _chatRobotHidden,
                                onDrag: _dragChat,
                                onDragEnd: _releaseChat,
                                child: child!,
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            if (_tourScreen != null)
              Positioned.fill(
                child: AppTour(
                  key: ValueKey('tour-$_tourScreen'),
                  steps: _tourScripts[_tourScreen]!,
                  onSelectTab: _selectTab,
                  onFinished: _finishTour,
                  onStepChanged: (step) => setState(
                    () => _tourShowsChat =
                        _tourScripts[_tourScreen]![step].target ==
                        _chatLayerKey,
                  ),
                  home: _chatLayerKey,
                ),
              ),
            // Propped like a tent, the app is a glance screen, not tabs.
            if (DuoPose.tentOf(context))
              const Positioned.fill(child: DeskMode()),
            if (_startupSplashMounted)
              Positioned.fill(
                child: const AbsorbPointer(
                  child: RepaintBoundary(child: LaunchSplash()),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // No GlobalKey here: the insight bar crossfades this button, so two copies
  // can briefly coexist, which a GlobalKey forbids.
  // No GlobalKey here: the insight bar crossfades this button, so two copies
  // can briefly coexist, which a GlobalKey forbids.
  /// The Vivordo AI button: a glass circle like the tab bar, with the 3D
  /// robot standing in it.
  Widget _buildChatButton(int waves, int cheers) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: context.vivordoColors.shadow,
            blurRadius: 20,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: _glass(
        radius: ContextualInsightBar.buttonSize / 2,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withValues(alpha: isDark ? .10 : .6),
            ),
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: VivordoRobot3D(size: 46, waves: waves, cheers: cheers),
            ),
          ),
        ),
      ),
    );
  }

  /// Liquid glass, or the solid card colour with iOS Reduce Transparency on.
  Widget _glass({required double radius, required Widget child}) =>
      ValueListenableBuilder<bool>(
        valueListenable: ReduceTransparency.enabled,
        child: child,
        builder: (context, solid, child) => solid
            ? ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: ColoredBox(
                  color: context.vivordoColors.card,
                  child: child,
                ),
              )
            : LiquidGlassLayer(
                settings: _glassSettings(),
                child: LiquidGlass(
                  shape: LiquidRoundedSuperellipse(borderRadius: radius),
                  clipBehavior: Clip.antiAlias,
                  child: child!,
                ),
              ),
      );

  /// Liquid glass for the tab bar and the AI button, cached per brightness.
  LiquidGlassSettings _glassSettings() {
    final colors = context.vivordoColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (_cachedGlassSettingsIsDark != isDark) {
      _cachedGlassSettingsIsDark = isDark;
      _cachedGlassSettings = LiquidGlassSettings(
        refractiveIndex: 1.16,
        thickness: 22,
        blur: 10,
        chromaticAberration: .006,
        saturation: isDark ? 1.25 : 1.4,
        lightIntensity: isDark ? .55 : .9,
        ambientStrength: isDark ? .18 : .4,
        lightAngle: math.pi / 4,
        glassColor: isDark
            ? colors.card.withValues(alpha: .48)
            : Colors.white.withValues(alpha: .42),
      );
    }
    return _cachedGlassSettings!;
  }

  /// The floating tab bar; [vertical] stands it on its end for the Duo's
  /// trailing-edge strip, the same capsule with the tabs stacked.
  Widget _buildFloatingNavBar({bool vertical = false}) {
    final colors = context.vivordoColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    const items = [
      (CupertinoIcons.house_fill, 'Home'),
      (CupertinoIcons.calendar_today, 'My Day'),
      (Icons.fingerprint_rounded, 'Scan'),
      (Icons.fitness_center_rounded, 'Fitness'),
      (CupertinoIcons.chart_bar_fill, 'Metrics'),
    ];

    // Apple's iOS 26 tab bar shape and size, measured from Files: a 62pt
    // capsule whose selected tab sits in a capsule inset 4pt. Colours stay
    // Vivordo's: a purple pill behind the selected tab.
    return RepaintBoundary(
      key: _navBarKey,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(_navBarHeight / 2),
          boxShadow: [
            BoxShadow(
              color: colors.shadow,
              blurRadius: 20,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: _glass(
          radius: _navBarHeight / 2,
          child: Material(
            color: Colors.transparent,
            child: Container(
              height: vertical
                  ? (_navBarHeight - 8) * items.length + 8
                  : _navBarHeight,
              width: vertical ? _navBarHeight : null,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_navBarHeight / 2),
                border: Border.all(
                  color: Colors.white.withValues(alpha: isDark ? .10 : .6),
                ),
              ),
              child: Stack(
                children: [
                  // The selection lens slides to the chosen tab. Placed
                  // by fraction, so it keeps up while the bar widens.
                  AnimatedAlign(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    alignment: vertical
                        ? Alignment(
                            0,
                            -1 + 2 * _selectedIndex / (items.length - 1),
                          )
                        : Alignment(
                            -1 + 2 * _selectedIndex / (items.length - 1),
                            0,
                          ),
                    child: FractionallySizedBox(
                      widthFactor: vertical ? 1 : 1 / items.length,
                      heightFactor: vertical ? 1 / items.length : 1,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: const StadiumBorder(),
                          color: primaryPurple,
                        ),
                      ),
                    ),
                  ),
                  Flex(
                    direction: vertical ? Axis.vertical : Axis.horizontal,
                    // Stood on end, the column is only as wide as its widest
                    // label unless stretched, and sat left of the lens.
                    crossAxisAlignment: vertical
                        ? CrossAxisAlignment.stretch
                        : CrossAxisAlignment.center,
                    children: [
                      for (final (index, (icon, label)) in items.indexed)
                        Expanded(child: _navItem(icon, label, index)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _navItem(IconData icon, String label, int index) {
    bool isActive = _selectedIndex == index;
    final isWorkoutPulse =
        index == 3 && FitnessWorkoutTimerState.isRunning.value;
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: isActive,
        child: _navItemButton(icon, label, index, isActive, isWorkoutPulse),
      ),
    );
  }

  Widget _navItemButton(
    IconData icon,
    String label,
    int index,
    bool isActive,
    bool isWorkoutPulse,
  ) {
    final color = isActive
        ? Colors.white
        : index == 2
        ? primaryPurple
        : context.vivordoColors.textSecondary;
    final iconWidget = Icon(icon, color: color, size: 24);
    return InkWell(
      onTap: () {
        if (index == _selectedIndex) {
          _reselectTab(index);
          return;
        }
        // The standard iOS selection tick, only when the tab actually changes.
        unawaited(HapticFeedback.selectionClick());
        _selectTab(index);
      },
      customBorder: const StadiumBorder(),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (isWorkoutPulse)
            // Without this boundary the pulse repaints the whole liquid
            // glass nav bar every frame.
            RepaintBoundary(
              child: AnimatedBuilder(
                animation: _fitnessPulseController,
                // Purple while a workout runs, as before.
                child: Icon(
                  icon,
                  color: isActive ? Colors.white : primaryPurple,
                  size: 24,
                ),
                builder: (context, child) {
                  final pulse = _fitnessPulseController.value;
                  return Transform.scale(
                    scale: 1 + (pulse * .18),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: primaryPurple.withValues(
                              alpha: .16 + (pulse * .34),
                            ),
                            blurRadius: 5 + (pulse * 10),
                            spreadRadius: pulse * 2,
                          ),
                        ],
                      ),
                      child: child,
                    ),
                  );
                },
              ),
            )
          else
            iconWidget,
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            // The bar keeps its height; iOS tab labels stop growing early too.
            textScaler: MediaQuery.textScalerOf(
              context,
            ).clamp(maxScaleFactor: 1.15),
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// The platform's page transition, with every screen above a tab's own page
/// ending [bottom] above the screen's edge, clear of the floating tab bar.
class _AboveTabBarTransitions extends PageTransitionsBuilder {
  const _AboveTabBarTransitions({
    required this.base,
    required this.bottom,
    required this.background,
  });

  final PageTransitionsTheme base;
  final double bottom;
  final Color background;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => base.buildTransitions(
    route,
    context,
    animation,
    secondaryAnimation,
    route.isFirst || bottom == 0
        ? child
        : ColoredBox(
            color: background,
            // The home-indicator inset stays: pages size their bottom
            // spacing for it and the AI button above it.
            child: Padding(
              padding: EdgeInsets.only(bottom: bottom),
              child: child,
            ),
          ),
  );
}

class _ContentNavigatorObserver extends NavigatorObserver {
  _ContentNavigatorObserver(this.onChanged);

  final VoidCallback onChanged;
  final List<Route<dynamic>> _routes = [];
  Route<dynamic>? get topRoute => _routes.lastOrNull;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
    onChanged();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    onChanged();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    onChanged();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (index >= 0) {
      if (newRoute == null) {
        _routes.removeAt(index);
      } else {
        _routes[index] = newRoute;
      }
    }
    onChanged();
  }
}

class _SheetClipper extends CustomClipper<Path> {
  const _SheetClipper();

  @override
  Path getClip(Size size) => Path()
    ..addRRect(
      RRect.fromRectAndCorners(
        Offset.zero & size,
        topLeft: const Radius.circular(20),
        topRight: const Radius.circular(20),
      ),
    );

  @override
  bool shouldReclip(_SheetClipper oldClipper) => false;
}
