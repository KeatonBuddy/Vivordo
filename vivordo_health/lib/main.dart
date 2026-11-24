import 'dart:async';
import 'package:vivordo_health/src/services/active_workout_navigation.dart';
import 'package:vivordo_health/src/services/daily_priority_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:foldable/foldable.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:vivordo_health/firebase_options.dart';
import 'package:vivordo_health/screens/home_screen.dart';
import 'package:vivordo_health/screens/main_navigation.dart';
import 'package:vivordo_health/src/services/notification_service.dart';
import 'package:vivordo_health/src/services/calendar_service.dart';
import 'package:vivordo_health/src/services/outlook_calendar_service.dart';
import 'package:vivordo_health/src/services/exercise_catalog_service.dart';
import 'package:vivordo_health/src/services/achievement_unlock_service.dart';
import 'package:vivordo_health/src/services/home_widget_service.dart';
import 'package:vivordo_health/src/services/workout_live_activity_service.dart';
import 'package:vivordo_health/src/services/health_service.dart';
import 'package:vivordo_health/src/services/fitbit_service.dart';
import 'package:vivordo_health/src/services/whoop_service.dart';
import 'package:vivordo_health/src/services/whoop_ble_heart_rate_service.dart';
import 'package:vivordo_health/src/services/analytics_service.dart';
import 'package:vivordo_health/src/services/stress_score_service.dart';
import 'package:vivordo_health/src/services/version_gate_service.dart';
import 'package:vivordo_health/src/services/subscription_service.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/widgets/achievement_banner.dart';
import 'package:vivordo_health/widgets/achievement_unlocked_dialog.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';
import 'package:vivordo_health/widgets/launch_splash.dart';
import 'screens/login_screen.dart';
import 'widgets/duo_layout.dart';
import 'screens/signup_screen.dart';
import 'screens/onboarding_flow_screen.dart';
import 'screens/email_verification_screen.dart';
import 'screens/force_update_screen.dart';
import 'screens/circle_screen.dart';
import 'screens/fitness_screen.dart';
import 'screens/physical_health_screen.dart';
import 'screens/stress_detail_screen.dart';
import 'screens/sleep_detail_screen.dart';
import 'screens/heart_rate_detail_screen.dart';
import 'screens/steps_detail_screen.dart';
import 'screens/month_calendar_screen.dart';
import 'screens/whats_new_screen.dart';
import 'screens/paywall_screen.dart';

// Change this identifier whenever a new release should display a fresh
// What's New screen. It is stored per user in Firestore.
const _whatsNewReleaseId = 'release_1_2_2026_11';

// Global navigator key for notification navigation
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
bool _openingExternalWorkout = false;

Future<void> openActiveWorkoutFromExternal({
  bool createIfMissing = false,
}) async {
  if (FirebaseAuth.instance.currentUser == null) return;
  if (ActiveWorkoutNavigation.focusExisting() || _openingExternalWorkout) {
    return;
  }
  _openingExternalWorkout = true;
  try {
    if (!await prepareActiveWorkoutForLaunch(
      createIfMissing: createIfMissing,
    )) {
      return;
    }
    NavigatorState? navigator;
    for (var attempt = 0; attempt < 20 && navigator == null; attempt++) {
      navigator = navigatorKey.currentState;
      if (navigator == null) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    if (navigator == null || FirebaseAuth.instance.currentUser == null) return;
    if (ActiveWorkoutNavigation.focusExisting()) return;
    unawaited(navigator.pushNamed('/active-workout'));
    await WidgetsBinding.instance.endOfFrame;
  } finally {
    _openingExternalWorkout = false;
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // debugPrint still prints in release builds, into the device log; the
  // app's messages include account ids and scores.
  if (kReleaseMode) debugPrint = (String? message, {int? wrapWidth}) {};
  // iPhone Duo hinge; returns at once on every other phone.
  unawaited(DuoHinge.start());
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  unawaited(HomeWidgetService.watchCapacityActivityTokens());
  FirebaseAuth.instance.authStateChanges().listen((user) {
    // Signed in (including at launch): save any check-ins tapped on the Mood
    // widget. Signed out: stop the widget taking them.
    unawaited(
      user == null
          ? HomeWidgetService.clearAccountSnapshot()
          : HomeWidgetService.syncMoodWidget(),
    );
    if (user != null) unawaited(HomeWidgetService.syncWatchActions());
  });
  HealthService.listenForNewSleep();

  // Uncomment to route Cloud Function calls to the local emulator instead of
  // the deployed function. Requires `firebase emulators:start --only functions`.
  // if (kDebugMode) {
  //   FirebaseFunctions.instance.useFunctionsEmulator('localhost', 5001);
  // }

  // Initialize notification service
  await NotificationService().initialize();
  if (FirebaseAuth.instance.currentUser == null) {
    await NotificationService().clearUserReminders();
  }

  runApp(
    // Only one provider: the auth state stream.
    // UserModel data is loaded per-screen (profile) or via HealthService
    // (consent). A second StreamProvider<UserModel?> reading User? at creation
    // time always got null (initialData) and created a broken/wasted Firestore
    // listener — removed to reduce concurrent listener count.
    MultiProvider(
      providers: [
        StreamProvider<User?>(
          // userChanges() (not authStateChanges()) — it's the one Firebase
          // guarantees re-emits after currentUser.reload(), which is how
          // EmailVerificationScreen picks up a newly-verified email.
          // authStateChanges() only fires on sign-in/out, so AuthGate would
          // keep reading a stale, still-unverified User forever after
          // verification, even though reload() elsewhere already saw it flip.
          create: (_) => FirebaseAuth.instance.userChanges(),
          // Seed the provider from Firebase's restored session so an already
          // signed-in user does not briefly see LoginScreen while waiting for
          // the first stream event.
          initialData: FirebaseAuth.instance.currentUser,
        ),
        ChangeNotifierProxyProvider<User?, ThemeController>(
          create: (_) {
            final controller = ThemeController();
            // The Watch shows workouts in the same units.
            void publish() => HomeWidgetService.publishUnits(controller.units);
            controller.addListener(publish);
            publish();
            return controller;
          },
          update: (_, user, controller) =>
              (controller ?? ThemeController())..bindUser(user),
        ),
      ],
      // VersionGate checks Remote Config alongside MyApp — kept as the
      // provider's child (not wrapping the providers) so VersionGate's
      // descendants still have User?/ThemeController available via context.
      child: const VersionGate(),
    ),
  );
}

/// Checks the installed app version against Remote Config once per app
/// launch, without holding up the first screen.
/// Deliberately NOT built as part of the '/' route inside MyApp — AuthGate
/// is reached via pushNamedAndRemoveUntil('/', ...) repeatedly during normal
/// use (after login, signup, email verification), and the check should run
/// once, not on every one of those.
class VersionGate extends StatefulWidget {
  const VersionGate({super.key});

  @override
  State<VersionGate> createState() => _VersionGateState();
}

class _VersionGateState extends State<VersionGate> {
  // Created once so rebuilds don't re-run the check.
  final _results = VersionGateService.watch();

  @override
  Widget build(BuildContext context) {
    // The app shows at once; the gate only closes if the config on the
    // device, or the fetch that follows, says this version is too old.
    return StreamBuilder<VersionCheckResult>(
      stream: _results,
      builder: (context, snapshot) {
        final result = snapshot.data;
        if (result != null && result.updateRequired) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: VivordoTheme.light,
            darkTheme: VivordoTheme.dark,
            themeMode: ThemeMode.system,
            home: ForceUpdateScreen(updateUrl: result.updateUrl),
          );
        }
        return const MyApp();
      },
    );
  }
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  bool _openingWidget = false;
  StreamSubscription<AchievementUnlock>? _achievementUnlockSubscription;
  final List<AchievementUnlock> _pendingAchievementUnlocks = [];
  Timer? _achievementBannerDelay;
  OverlayEntry? _achievementBanner;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WorkoutLiveActivityService.configureLaunchHandler(_openActiveWorkout);
      HomeWidgetService.configureLaunchHandler(_openWidgetDestination);
    });
    _achievementUnlockSubscription = AchievementUnlockService.unlocks.listen(
      _queueAchievementUnlock,
    );
  }

  void _queueAchievementUnlock(AchievementUnlock achievement) {
    _pendingAchievementUnlocks.add(achievement);
    // Unlocks that land together (one sync) share one banner.
    _achievementBannerDelay?.cancel();
    _achievementBannerDelay = Timer(
      const Duration(milliseconds: 600),
      _showAchievementBanner,
    );
  }

  void _showAchievementBanner() {
    if (_pendingAchievementUnlocks.isEmpty) return;
    final overlay = navigatorKey.currentState?.overlay;
    if (overlay == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _showAchievementBanner(),
      );
      return;
    }
    final unlocks = List.of(_pendingAchievementUnlocks);
    _pendingAchievementUnlocks.clear();
    _achievementBanner?.remove();
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => AchievementBanner(
        unlocks: unlocks,
        onOpen: () => unawaited(_celebrateAchievements(unlocks)),
        onDismissed: () {
          if (_achievementBanner != entry) return;
          _achievementBanner = null;
          entry.remove();
        },
      ),
    );
    _achievementBanner = entry;
    overlay.insert(entry);
  }

  /// The full celebration, one achievement after another, from the banner.
  Future<void> _celebrateAchievements(List<AchievementUnlock> unlocks) async {
    for (final achievement in unlocks) {
      final context = navigatorKey.currentContext;
      if (context == null) return;
      await showGeneralDialog<void>(
        context: context,
        // Opened on purpose from the banner, so a tap outside can close it.
        barrierDismissible: true,
        barrierLabel: 'Achievement unlocked',
        barrierColor: Colors.black.withValues(alpha: .82),
        transitionDuration: const Duration(milliseconds: 320),
        pageBuilder: (dialogContext, animation, secondaryAnimation) =>
            AchievementUnlockedDialog(
              achievement: achievement,
              onDismiss: () => Navigator.of(dialogContext).pop(),
            ),
        transitionBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutBack,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: animation,
            child: ScaleTransition(scale: curved, child: child),
          );
        },
      );
    }
  }

  Future<bool> _openWidgetDestination(String destination) async {
    if (_openingWidget) return false;
    if (!const {
      'home',
      'capacity',
      'fitness',
      'calendar',
      'myday',
      'mood',
      'workout',
      'stress',
      'sleep',
      'heartrate',
      'steps',
    }.contains(destination)) {
      return false;
    }
    _openingWidget = true;
    try {
      var user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        try {
          user = await FirebaseAuth.instance
              .authStateChanges()
              .firstWhere((candidate) => candidate != null)
              .timeout(const Duration(seconds: 5));
        } on TimeoutException {
          return false;
        }
      }

      NavigatorState? navigator;
      for (var attempt = 0; attempt < 50 && navigator == null; attempt++) {
        navigator = navigatorKey.currentState;
        if (navigator == null) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
      if (navigator == null || !mounted) return false;

      if (destination == 'workout') {
        await openActiveWorkoutFromExternal(createIfMissing: true);
        return true;
      }
      // Switch the open app's tab instead of rebuilding it under a new
      // route, which replayed the launch splash and dropped the account
      // gates below it.
      void openTab(int index, {String? route}) =>
          MainNavigationScreen.openTab(navigator!, index, route: route);

      if (destination == 'mood') {
        HomeScreen.moodCheckInRequested.value = true;
        openTab(0);
        return true;
      }

      // The Capacity widget opens My Day, where Capacity lives.
      if (destination == 'myday' || destination == 'capacity') {
        openTab(1);
        return true;
      }

      if (destination == 'fitness') {
        openTab(3);
        return true;
      }

      // Detail screens open inside their tab, under the tab bar.
      if (destination == 'calendar') {
        openTab(1, route: '/full-calendar');
        return true;
      }

      openTab(
        0,
        route: switch (destination) {
          'stress' => '/stress',
          'sleep' => '/sleep',
          'heartrate' => '/heart-rate',
          'steps' => '/steps',
          _ => null,
        },
      );
      return true;
    } finally {
      _openingWidget = false;
    }
  }

  Future<void> _openActiveWorkout() async {
    await openActiveWorkoutFromExternal();
  }

  @override
  void dispose() {
    WorkoutLiveActivityService.clearLaunchHandler();
    HomeWidgetService.clearLaunchHandler();
    _achievementUnlockSubscription?.cancel();
    _achievementBannerDelay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeController = context.watch<ThemeController>();
    return MaterialApp(
      navigatorKey: navigatorKey,
      navigatorObservers: [PullDownToCloseSheets.observer],
      title: 'Vivordo Health',
      debugShowCheckedModeBanner: false,
      // Tells Flutter where the fold is while an iPhone Duo is partly
      // folded, so alerts, sheets and menus open on one half and nothing
      // lies in the curve, as the system's own do. Opened flat it reports
      // no fold and they stay centred; on other phones it does nothing.
      builder: (context, child) => FoldableProvider(
        bridgeMode: DisplayFeatureBridgeMode.full,
        child: Actions(
          actions: {
            EditableTextTapOutsideIntent:
                CallbackAction<EditableTextTapOutsideIntent>(
                  onInvoke: (_) {
                    FocusManager.instance.primaryFocus?.unfocus();
                    return null;
                  },
                ),
          },
          child: PullDownToCloseSheets(child: child ?? const SizedBox.shrink()),
        ),
      ),
      theme: VivordoTheme.light,
      darkTheme: VivordoTheme.dark,
      // Picked when Increase Contrast is on.
      highContrastTheme: VivordoTheme.lightHighContrast,
      highContrastDarkTheme: VivordoTheme.darkHighContrast,
      themeMode: themeController.mode,
      initialRoute: '/',
      routes: {
        '/': (context) => const AuthGate(),
        '/signup': (context) => const SignupScreen(),
        '/home': (context) => const MainNavigationScreen(),
        '/calendar': (context) => const MainNavigationScreen(initialIndex: 1),
        '/full-calendar': (context) => const MonthCalendarScreen(),
        '/fitness': (context) => const MainNavigationScreen(initialIndex: 3),
        '/wellness': (context) => const PhysicalHealthScreen(),
        '/stress': (context) => const StressDetailScreen(),
        '/sleep': (context) => const SleepDetailScreen(),
        '/heart-rate': (context) => const HeartRateDetailScreen(),
        '/steps': (context) => const StepsDetailScreen(),
        '/scan': (context) => const MainNavigationScreen(initialIndex: 2),
        '/ai-chat': (context) => const MainNavigationScreen(initialIndex: 5),
        '/circle': (context) => const CircleScreen(),
        '/circle/challenges': (context) => const CircleScreen(initialTab: 1),
        '/active-workout': (context) => const ActiveWorkoutScreen(),
      },
    );
  }
}

/// AuthGate watches the auth state and routes accordingly.
/// On login it triggers a full 30-day HealthKit sync.
/// While logged in it syncs today's data every 3 minutes.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with WidgetsBindingObserver {
  String? _lastSyncedUid;
  Timer? _syncTimer;
  // Cached by uid so userChanges() firing more often than authStateChanges()
  // used to (token refresh, any profile update anywhere in the app) doesn't
  // re-run this Firestore read on every emission — only when the signed-in
  // user actually changes.
  String? _userDocUid;
  Future<DocumentSnapshot>? _userDocFuture;
  String? _locallyDismissedWhatsNewUid;

  void _dismissWhatsNew(String uid) {
    if (!mounted) return;
    setState(() => _locallyDismissedWhatsNewUid = uid);
    unawaited(_persistWhatsNewSeen(uid));
  }

  /// The copy saved on the phone first, so launch doesn't wait on the
  /// network. The server is asked when there is no copy, or when the copy
  /// says onboarding isn't done (it may have been finished on another
  /// device).
  static Future<DocumentSnapshot> _readUserDoc(String uid) async {
    final ref = FirebaseFirestore.instance.collection('users').doc(uid);
    try {
      final saved = await ref.get(const GetOptions(source: Source.cache));
      if (saved.exists && !needsOnboarding(saved.data())) return saved;
    } on FirebaseException {
      // Nothing saved yet.
    }
    return ref.get();
  }

  Future<void> _persistWhatsNewSeen(String uid) async {
    try {
      await FirebaseFirestore.instance.collection('users').doc(uid).update({
        'preferences.whatsNewSeenRelease': _whatsNewReleaseId,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (error) {
      debugPrint('Unable to persist What\'s New state: $error');
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (FirebaseAuth.instance.currentUser != null) {
      unawaited(WhoopBleHeartRateService.instance.startIfPaired());
    }
    // Sync HealthKit data every 3 minutes while the app is open, then retry
    // the stress score. computeAndSave() is otherwise only triggered from
    // HomeScreen.initState(), which only reruns when the user navigates
    // back to the Home tab — if the one attempt on app open fails (BaaS
    // cold start, network blip), nothing else ever retries it. This timer
    // is what makes the score keep trying in the background, same as any
    // other continuously-tracked metric, instead of getting stuck on
    // whatever the first attempt of the day happened to return.
    _syncTimer = Timer.periodic(const Duration(minutes: 3), (_) async {
      if (FirebaseAuth.instance.currentUser != null) {
        await HealthService().syncToday();
        await FitbitService.instance.syncInBackground();
        await WhoopService.instance.syncInBackground();
        StressScoreService.computeAndSave().catchError((_) {});
      }
    });
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Sync today's data whenever the app comes back to the foreground, and
  /// track foreground time as analytics sessions (resume opens a session,
  /// backgrounding closes it and records its duration).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(
        NotificationService().resumeFitnessGoals().catchError((Object _) {}),
      );
      if (FirebaseAuth.instance.currentUser != null) {
        unawaited(WhoopBleHeartRateService.instance.startIfPaired());
        HealthService().syncToday().whenComplete(() async {
          await FitbitService.instance.syncInBackground();
          await WhoopService.instance.syncInBackground();
        });
        unawaited(HomeWidgetService.refreshCalendarSnapshot());
        unawaited(HomeWidgetService.syncMoodWidget());
        unawaited(HomeWidgetService.syncWatchActions());
        unawaited(
          DailyPriorityService.refreshReminders().catchError((Object error) {
            debugPrint('Could not refresh priority reminders: $error');
          }),
        );
        AnalyticsService().startSession();
      }
    } else if (state == AppLifecycleState.paused) {
      // Keep the WHOOP BLE stream alive while iOS briefly backgrounds the app
      // for permission sheets and system UI. Cancelling during native service
      // discovery can race the plugin's connection event channel.
      unawaited(
        WhoopBleHeartRateService.instance.flush().catchError((Object _) {}),
      );
      AnalyticsService().endSession();
    } else if (state == AppLifecycleState.detached) {
      unawaited(WhoopBleHeartRateService.instance.stop());
      AnalyticsService().endSession();
    }
  }

  /// Full 30-day sync triggered once per login session (90 days the first
  /// time, HealthService.syncWithHistory). Also the point where we record the
  /// login and open the first analytics session for it.
  void _triggerFullSync(String uid) {
    if (_lastSyncedUid == uid) return;
    _lastSyncedUid = uid;
    HealthService().syncWithHistory().whenComplete(() async {
      await FitbitService.instance.syncInBackground(daysBack: 30);
      await WhoopService.instance.syncInBackground(daysBack: 30);
    });
    NotificationService().configureForUser(uid);
    unawaited(ExerciseCatalogService.prefetch());
    unawaited(
      SubscriptionService.signIn(uid).catchError((Object error) {
        debugPrint('RevenueCat setup failed: $error');
      }),
    );
    unawaited(HomeWidgetService.refreshCalendarSnapshot(force: true));
    AnalyticsService().logLogin();
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<User?>();

    if (user == null) {
      if (_lastSyncedUid != null) {
        NotificationService().clearUserReminders();
        unawaited(WhoopBleHeartRateService.instance.handleSignedOut());
        // Google and Outlook sign-ins belong to the phone, not the Vivordo
        // account: left connected, the next account read this one's
        // calendar.
        unawaited(CalendarService.signOut().catchError((Object _) {}));
        unawaited(OutlookCalendarService.signOut().catchError((Object _) {}));
      }
      _lastSyncedUid = null;
      _userDocUid = null;
      _userDocFuture = null;
      _locallyDismissedWhatsNewUid = null;
      // Clear the cached consent broadcast so the next login gets a fresh stream
      HealthService().clearConsentCache();
      return const LoginScreen();
    }

    // Blocks app access until the user has clicked the link in their
    // verification email. This is what actually prevents an account being
    // created and used with an address that doesn't exist — Firebase can't
    // check deliverability at signup, only that a real inbox opened the link.
    if (!user.emailVerified) {
      return const EmailVerificationScreen();
    }

    _triggerFullSync(user.uid);

    if (_userDocUid != user.uid) {
      _userDocUid = user.uid;
      _userDocFuture = _readUserDoc(user.uid);
    }

    return FutureBuilder<DocumentSnapshot>(
      future: _userDocFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const LaunchSplash();
        }

        if (snapshot.hasError) {
          return const MainNavigationScreen();
        }

        final data = snapshot.data?.data() as Map<String, dynamic>?;
        final preferences = data?['preferences'] as Map<String, dynamic>?;

        // Everyone, new or existing, signing in by email, Apple or Google,
        // completes the current onboarding once.
        if (needsOnboarding(data)) {
          return OnboardingFlowScreen(
            userDoc: data,
            onFinished: () async {
              // Onboarding covers what's new, so skip this release's recap.
              await _persistWhatsNewSeen(user.uid);
              if (!mounted) return;
              // Re-reads the user document, which now passes the check.
              setState(() => _userDocUid = null);
            },
          );
        }

        final seenRelease = preferences?['whatsNewSeenRelease'] as String?;
        final dismissedLocally = _locallyDismissedWhatsNewUid == user.uid;
        return PremiumGate(
          uid: user.uid,
          child: !dismissedLocally && seenRelease != _whatsNewReleaseId
              ? WhatsNewScreen(onDismiss: () => _dismissWhatsNew(user.uid))
              : MainNavigationScreen(
                  seenTours: data?['tours'] as Map<String, dynamic>?,
                ),
        );
      },
    );
  }
}
