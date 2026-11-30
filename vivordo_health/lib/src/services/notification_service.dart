import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:vivordo_health/main.dart'
    show navigatorKey, openActiveWorkoutFromExternal;
import 'package:vivordo_health/src/services/analytics_service.dart';
import 'package:vivordo_health/src/services/activity_goals_service.dart';
import 'package:vivordo_health/src/utils/fitness_goal_notifications.dart';
import 'package:vivordo_health/screens/main_navigation.dart';
import 'package:vivordo_health/src/utils/notification_navigation.dart';
import 'package:vivordo_health/firebase_options.dart';
import 'package:vivordo_health/src/services/daily_priority_service.dart';
import 'package:vivordo_health/src/services/day_record_service.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import '../utils/foreground_transaction.dart';
import 'package:vivordo_health/src/utils/priority_reminder.dart';

/// Function to handle background messages
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // The nightly silent push (functions/day_record_push.js): record today and
  // yesterday for Effort while the app is in the background.
  if (message.data['type'] != 'day_record_sync') return;
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }
  // A fresh background isolate restores the signed-in user asynchronously.
  await FirebaseAuth.instance.authStateChanges().first;
  await DayRecordService.sync(days: 2);
}

/// Notification Service - Singleton pattern for managing FCM notifications
/// Handles iOS push notifications using Firebase Cloud Messaging
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  static const int _dailyScanReminderBaseId = 1001;
  static const int _maxDailyScanReminders = 10;
  static const int _calendarCheckInReminderId = 1101;
  static const int _stepGoalNotificationId = 1201;
  static const int _activeCalorieGoalNotificationId = 1202;
  static const int _exerciseGoalNotificationId = 1203;
  static const int _fitnessRingNotificationId = 1204;

  /// Tonight's and the next six nights' wind-down reminders.
  static const int _windDownReminderBaseId = 1401;
  static const int _maxWindDownReminders = 7;

  /// The morning check-in reminder, today and the next six days.
  static const int _checkInReminderBaseId = 1501;
  static const int _maxCheckInReminders = 7;

  /// The Sunday weekly review reminder, repeating.
  static const int _weeklyReviewReminderId = 1601;

  factory NotificationService() {
    return _instance;
  }

  NotificationService._internal();

  final FirebaseMessaging _firebaseMessaging = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _localNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _isInitialized = false;
  Future<void> _priorityOperations = Future<void>.value();
  Future<void> _restTimerOperations = Future<void>.value();
  static const _restTimerNotificationId = 1301;

  Future<void> updateRestTimerNotification(DateTime? deadline) {
    final operation = _restTimerOperations.then((_) async {
      if (kIsWeb) return;
      await _localNotificationsPlugin.cancel(_restTimerNotificationId);
      if (deadline == null || !deadline.isAfter(DateTime.now())) return;
      try {
        await _localNotificationsPlugin.zonedSchedule(
          _restTimerNotificationId,
          'Rest timer finished',
          'Your rest is over. Ready for your next set?',
          tz.TZDateTime.from(deadline, tz.local),
          const NotificationDetails(
            iOS: DarwinNotificationDetails(
              presentAlert: true,
              presentSound: true,
              presentBanner: true,
              presentList: true,
            ),
            android: AndroidNotificationDetails(
              'workout_rest',
              'Workout rest timer',
              importance: Importance.high,
              priority: Priority.high,
            ),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: '{"screen":"active_workout","type":"rest_timer"}',
        );
      } on PlatformException catch (error) {
        // iOS refuses to schedule while notifications are denied.
        debugPrint('Rest timer notification not scheduled: $error');
      }
    });
    _restTimerOperations = operation.catchError((Object error) {
      debugPrint('Rest notification failed: $error');
    });
    return operation;
  }

  bool _dailyScanRemindersEnabled = false;
  bool _calendarCheckInReminderEnabled = true;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _fitnessGoalSubscription;
  String? _configuredUid;
  bool _evaluatingFitnessGoals = false;
  QueryDocumentSnapshot<Map<String, dynamic>>? _queuedFitnessDocument;

  Future<void> resumeFitnessGoals() async {
    final uid = _configuredUid;
    if (uid != null) await _evaluateLatestFitnessGoals(uid);
  }

  DateTime? _lastCalendarEventEnd;
  List<int> _scanReminderMinutes = [9 * 60, 17 * 60];

  Future<void> configureForUser(String uid) async {
    if (_configuredUid != uid) {
      await _removeCurrentFcmToken();
      _configuredUid = null;
      await cancelPriorityReminders();
      await cancelCalendarCheckIn();
      await _fitnessGoalSubscription?.cancel();
      _fitnessGoalSubscription = null;
      _lastCalendarEventEnd = null;
      _configuredUid = uid;
    }

    await _persistCurrentFcmToken();

    final snapshot = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .get();
    final preferences = snapshot.data()?['preferences'] as Map?;
    final savedTimes =
        (preferences?['scanReminderTimes'] as List?)
            ?.whereType<num>()
            .map((value) => value.toInt().clamp(0, 1439).toInt())
            .toSet()
            .toList() ??
        [];
    if (savedTimes.isNotEmpty) {
      savedTimes.sort();
      _scanReminderMinutes = savedTimes.take(_maxDailyScanReminders).toList();
    } else {
      final morning =
          ((preferences?['scanReminderMorningMinutes'] as num?)?.toInt() ??
                  9 * 60)
              .clamp(0, 1439)
              .toInt();
      final evening =
          ((preferences?['scanReminderEveningMinutes'] as num?)?.toInt() ??
                  17 * 60)
              .clamp(0, 1439)
              .toInt();
      _scanReminderMinutes = {morning, evening}.toList()..sort();
    }
    // Scan reminders are off unless switched on in Settings.
    await setDailyScanRemindersEnabled(
      preferences?['scanReminderEnabled'] == true,
    );
    await setCalendarCheckInReminderEnabled(
      preferences?['checkInReminderEnabled'] != false,
    );
    await _startFitnessGoalListener(uid);
    try {
      await DailyPriorityService.refreshReminders(force: true);
    } catch (error) {
      debugPrint('Could not refresh priority reminders: $error');
    }
  }

  /// Call before signing out: the push token can only be removed while still
  /// signed in (the rules reject it afterwards), and left behind, this phone
  /// keeps getting the account's notifications. Never holds sign-out up for
  /// long: a Firestore delete doesn't complete while offline.
  Future<void> prepareForSignOut() async {
    try {
      await clearUserReminders().timeout(const Duration(seconds: 4));
    } catch (error) {
      debugPrint('NotificationService: sign-out cleanup incomplete: $error');
    }
  }

  Future<void> clearUserReminders() async {
    await updateRestTimerNotification(null);
    await _removeCurrentFcmToken();
    _configuredUid = null;
    await cancelPriorityReminders();
    _lastCalendarEventEnd = null;
    _dailyScanRemindersEnabled = false;
    _calendarCheckInReminderEnabled = false;
    await _fitnessGoalSubscription?.cancel();
    _fitnessGoalSubscription = null;
    await cancelDailyScanReminder();
    await cancelCalendarCheckIn();
    await cancelWeeklyReviewReminder();
    await cancelCheckInReminders();
    await cancelWindDownReminders();
  }

  /// Removes local notification state after the server has deleted an account.
  Future<void> clearAfterAccountDeletion() async {
    await updateRestTimerNotification(null);
    _configuredUid = null;
    await _priorityOperations;
    _lastCalendarEventEnd = null;
    _dailyScanRemindersEnabled = false;
    _calendarCheckInReminderEnabled = false;
    await _fitnessGoalSubscription?.cancel();
    _fitnessGoalSubscription = null;
    if (kIsWeb) return;
    await _localNotificationsPlugin.cancelAll();
    await _firebaseMessaging.deleteToken();
  }

  Future<void> setDailyScanRemindersEnabled(bool enabled) async {
    _dailyScanRemindersEnabled = enabled;
    if (!enabled) {
      await cancelDailyScanReminder();
      return;
    }

    await cancelDailyScanReminder();
    for (var index = 0; index < _scanReminderMinutes.length; index++) {
      final minutes = _scanReminderMinutes[index];
      await scheduleDailyScanReminder(
        hour: minutes ~/ 60,
        minute: minutes % 60,
        notificationId: _dailyScanReminderBaseId + index,
      );
    }
  }

  Future<void> setDailyScanReminderTimes(List<int> reminderTimes) async {
    if (reminderTimes.isEmpty) {
      throw ArgumentError('At least one scan reminder is required.');
    }
    _scanReminderMinutes =
        reminderTimes
            .map((minutes) => minutes.clamp(0, 1439).toInt())
            .toSet()
            .take(_maxDailyScanReminders)
            .toList()
          ..sort();
    if (_dailyScanRemindersEnabled) {
      await setDailyScanRemindersEnabled(true);
    }
  }

  Future<void> setCalendarCheckInReminderEnabled(bool enabled) async {
    _calendarCheckInReminderEnabled = enabled;
    if (!enabled) {
      await cancelCalendarCheckIn();
      return;
    }

    final eventEnd = _lastCalendarEventEnd;
    if (eventEnd != null) await scheduleCalendarCheckIn(eventEnd);
  }

  Future<void> setFitnessNotificationsEnabled(bool enabled) async {
    if (!enabled) return;
    final uid = _configuredUid;
    if (uid == null) return;
    await _evaluateLatestFitnessGoals(uid);
  }

  Future<void> _startFitnessGoalListener(String uid) async {
    await _fitnessGoalSubscription?.cancel();
    _fitnessGoalSubscription = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .orderBy(FieldPath.documentId, descending: true)
        .limit(1)
        .snapshots()
        .listen(
          (snapshot) {
            if (snapshot.docs.isEmpty) return;
            unawaited(_evaluateFitnessGoals(uid, snapshot.docs.first));
          },
          onError: (Object error) {
            debugPrint(
              'NotificationService: Fitness goal listener failed: $error',
            );
          },
        );
  }

  Future<void> _evaluateLatestFitnessGoals(String uid) async {
    final snapshot = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .orderBy(FieldPath.documentId, descending: true)
        .limit(1)
        .get();
    if (snapshot.docs.isEmpty) return;
    await _evaluateFitnessGoals(uid, snapshot.docs.first);
  }

  Future<void> _evaluateFitnessGoals(
    String uid,
    QueryDocumentSnapshot<Map<String, dynamic>> dailyDocument,
  ) async {
    if (_configuredUid == uid && _evaluatingFitnessGoals) {
      _queuedFitnessDocument = dailyDocument;
      return;
    }
    if (!canRunForegroundTransaction ||
        _evaluatingFitnessGoals ||
        _configuredUid != uid ||
        dailyDocument.id != localDayKey(DateTime.now())) {
      return;
    }

    _evaluatingFitnessGoals = true;
    try {
      final dayKey = dailyDocument.id;
      final userReference = FirebaseFirestore.instance
          .collection('users')
          .doc(uid);
      final newlyReached = await FirebaseFirestore.instance
          .runTransaction<List<FitnessGoalNotificationType>>((
            transaction,
          ) async {
            requireForegroundTransaction();
            final userSnapshot = await transaction.get(userReference);
            final userData = userSnapshot.data();
            final preferences = userData?['preferences'] as Map?;
            if (preferences?['fitnessNotificationsEnabled'] == false) {
              return const [];
            }

            final goals = ActivityGoals.fromUserData(userData);
            final reached = reachedFitnessGoalNotifications(
              dailyMetrics: dailyDocument.data(),
              stepsGoal: goals.steps,
              activeCaloriesGoal: goals.activeCalories,
              exerciseMinutesGoal: goals.exerciseMinutes,
            );
            final notificationState = userData?['notificationState'] as Map?;
            final lastNotified =
                notificationState?['fitnessGoalLastNotified'] as Map? ?? {};
            final unclaimed = reached
                .where((type) => lastNotified[type.storageKey] != dayKey)
                .toList();
            if (unclaimed.isEmpty) return const [];

            transaction.update(userReference, {
              for (final type in unclaimed)
                'notificationState.fitnessGoalLastNotified.${type.storageKey}':
                    dayKey,
            });
            return unclaimed;
          });

      if (newlyReached.isEmpty) return;
      final userSnapshot = await userReference.get();
      final goals = ActivityGoals.fromUserData(userSnapshot.data());
      for (final type in newlyReached) {
        await _showFitnessGoalNotification(type, goals);
      }
    } catch (error) {
      debugPrint(
        'NotificationService: Could not evaluate fitness goals: $error',
      );
    } finally {
      _evaluatingFitnessGoals = false;
      final queued = _queuedFitnessDocument;
      _queuedFitnessDocument = null;
      if (queued != null &&
          _configuredUid == uid &&
          canRunForegroundTransaction) {
        unawaited(_evaluateFitnessGoals(uid, queued));
      }
    }
  }

  Future<void> _showFitnessGoalNotification(
    FitnessGoalNotificationType type,
    ActivityGoals goals,
  ) async {
    final (title, body) = switch (type) {
      FitnessGoalNotificationType.steps => (
        'Step goal complete',
        'You reached your ${_formattedNumber(goals.steps)}-step goal today.',
      ),
      FitnessGoalNotificationType.activeCalories => (
        'Active calorie goal complete',
        'You burned ${_formattedNumber(goals.activeCalories)} active calories today.',
      ),
      FitnessGoalNotificationType.exerciseMinutes => (
        'Exercise goal complete',
        'You completed ${_formattedNumber(goals.exerciseMinutes)} exercise minutes today.',
      ),
      FitnessGoalNotificationType.allRings => (
        'Fitness ring complete',
        'You filled all three fitness rings today. Great work!',
      ),
    };
    await showLocalNotification(
      notificationId: switch (type) {
        FitnessGoalNotificationType.steps => _stepGoalNotificationId,
        FitnessGoalNotificationType.activeCalories =>
          _activeCalorieGoalNotificationId,
        FitnessGoalNotificationType.exerciseMinutes =>
          _exerciseGoalNotificationId,
        FitnessGoalNotificationType.allRings => _fitnessRingNotificationId,
      },
      title: title,
      body: body,
      payload: jsonEncode({
        'screen': 'fitness',
        'type': 'fitness_goal_${type.storageKey}',
      }),
    );
  }

  String _formattedNumber(int value) => value.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );

  /// Asks the OS for notification permission (onboarding's last step; iOS and
  /// Android 13+ show the prompt once). Returns whether notifications can show.
  Future<bool> requestPermission() async {
    if (kIsWeb) return true;
    final settings = await _firebaseMessaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  /// Whether notifications are turned off for Vivordo in iOS Settings
  /// (asked and refused, or switched off later). Never prompts.
  Future<bool> turnedOffInSettings() async {
    if (kIsWeb || !Platform.isIOS) return false;
    final settings = await _firebaseMessaging.getNotificationSettings();
    return settings.authorizationStatus == AuthorizationStatus.denied;
  }

  /// Initialize the notification service
  /// Should be called once in main() after Firebase.initializeApp()
  Future<void> initialize() async {
    if (_isInitialized) return;

    if (kIsWeb) {
      debugPrint(
        'NotificationService: Web platform detected, skipping initialization',
      );
      _isInitialized = true;
      return;
    }

    try {
      tz.initializeTimeZones();
      final deviceTimeZone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(deviceTimeZone.identifier));
      debugPrint(
        'NotificationService: Local timezone set to ${deviceTimeZone.identifier}',
      );

      // The iOS permission prompt waits for onboarding's last step
      // (requestPermission), so it's asked with context, not at launch.
      const DarwinInitializationSettings initializationSettingsIOS =
          DarwinInitializationSettings(
            requestSoundPermission: false,
            requestBadgePermission: false,
            requestAlertPermission: false,
          );

      const InitializationSettings initializationSettings =
          InitializationSettings(
            iOS: initializationSettingsIOS,
            android: AndroidInitializationSettings('ic_stat_vivordo'),
          );

      await _localNotificationsPlugin.initialize(
        initializationSettings,
        onDidReceiveNotificationResponse: _onNotificationTapped,
      );

      // Remove the temporary notification used while testing scheduling.
      await _localNotificationsPlugin.cancel(1003);

      final launchDetails = await _localNotificationsPlugin
          .getNotificationAppLaunchDetails();
      final launchResponse = launchDetails?.notificationResponse;
      if (launchDetails?.didNotificationLaunchApp == true &&
          launchResponse != null) {
        _onNotificationTapped(launchResponse);
      }

      // Listen for token refresh
      _firebaseMessaging.onTokenRefresh.listen((newToken) async {
        debugPrint('NotificationService: FCM token refreshed');
        try {
          await _persistFcmToken(newToken);
        } catch (error) {
          debugPrint(
            'NotificationService: Could not store refreshed token: $error',
          );
        }
      });

      // Get and log FCM token after APNs token is available on iOS.
      try {
        if (Platform.isIOS) {
          String? apnsToken;

          for (int attempt = 1; attempt <= 10; attempt++) {
            apnsToken = await _firebaseMessaging.getAPNSToken();

            if (apnsToken != null) {
              debugPrint('NotificationService: APNs token received');
              break;
            }

            debugPrint(
              'NotificationService: APNs token not available yet, retrying ($attempt/10)',
            );
            await Future.delayed(const Duration(seconds: 1));
          }

          if (apnsToken == null) {
            debugPrint(
              'NotificationService: Warning - APNs token still unavailable; skipping FCM token for now',
            );
          } else {
            final token = await _firebaseMessaging.getToken();
            debugPrint('NotificationService: FCM token received');
            await _persistFcmToken(token);
          }
        } else {
          final token = await _firebaseMessaging.getToken();
          debugPrint('NotificationService: FCM token received');
          await _persistFcmToken(token);
        }
      } catch (e) {
        debugPrint(
          'NotificationService: Warning - Could not get FCM token: $e',
        );
      }

      // Handle foreground messages
      FirebaseMessaging.onMessage.listen(_handleForegroundMessage);

      // Handle background messages
      FirebaseMessaging.onBackgroundMessage(
        _firebaseMessagingBackgroundHandler,
      );

      // Handle notification tap when app is in background but not terminated
      FirebaseMessaging.onMessageOpenedApp.listen(_handleNotificationTap);

      // Check if app was opened from a terminated state by tapping notification
      RemoteMessage? initialMessage = await _firebaseMessaging
          .getInitialMessage();
      if (initialMessage != null) {
        _handleNotificationTap(initialMessage);
      }

      _isInitialized = true;
      debugPrint('NotificationService: Initialization complete');
    } catch (e) {
      debugPrint('NotificationService: Error during initialization: $e');
    }
  }

  /// Handle foreground messages by showing local notification
  void _handleForegroundMessage(RemoteMessage message) {
    debugPrint(
      'NotificationService: Foreground message received: ${message.messageId}',
    );

    if (message.notification != null) {
      showLocalNotification(
        title: message.notification?.title ?? 'New Notification',
        body: message.notification?.body ?? '',
        payload: jsonEncode(message.data),
      );
    }
  }

  /// Handle notification tap
  void _handleNotificationTap(RemoteMessage message) {
    debugPrint(
      'NotificationService: Notification tapped, data: ${message.data}',
    );
    final screen = message.data['screen'] as String?;
    AnalyticsService().logNotificationTap(
      notificationType: message.data['type'] as String? ?? 'remote',
      screen: screen,
    );
    if (message.data['type'] == 'rest_timer') {
      unawaited(openActiveWorkoutFromExternal());
      return;
    }
    _navigateToNotificationScreen(
      screen,
      type: message.data['type'] as String?,
    );
  }

  /// Handle local notification tap
  void _onNotificationTapped(NotificationResponse response) {
    debugPrint(
      'NotificationService: Local notification tapped, payload: ${response.payload}',
    );

    String? screen;
    String? type;
    final payload = response.payload;
    if (payload != null) {
      try {
        final data = jsonDecode(payload) as Map<String, dynamic>;
        screen = data['screen'] as String?;
        type = data['type'] as String?;
      } catch (e) {
        debugPrint('NotificationService: Invalid notification payload: $e');
      }
    }

    AnalyticsService().logNotificationTap(
      notificationType: type ?? 'local',
      screen: screen,
    );
    if (type == 'rest_timer') {
      unawaited(openActiveWorkoutFromExternal());
      return;
    }
    _navigateToNotificationScreen(screen, type: type);
  }

  void _navigateToNotificationScreen(String? screen, {String? type}) {
    unawaited(_openNotificationRouteStack(screen, type: type));
  }

  Future<void> _openNotificationRouteStack(
    String? screen, {
    String? type,
  }) async {
    if (screen == 'active_workout') {
      await openActiveWorkoutFromExternal();
      return;
    }
    NavigatorState? navigator;
    for (var attempt = 0; attempt < 20 && navigator == null; attempt++) {
      navigator = navigatorKey.currentState;
      if (navigator == null) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    if (navigator == null) return;

    // Switch the running app's tab rather than rebuilding it, which
    // replayed the launch splash and dropped the account gates.
    // A screen to push opens inside the tab, under the tab bar, so back
    // and the iOS swipe-back return to the tab.
    final destination = notificationDestination(screen, type: type);
    MainNavigationScreen.openTab(
      navigator,
      destination.tab,
      route: destination.push,
    );
  }

  Future<void> _persistCurrentFcmToken() async {
    try {
      await _persistFcmToken(await _firebaseMessaging.getToken());
    } catch (error) {
      debugPrint(
        'NotificationService: Could not refresh stored FCM token: $error',
      );
    }
  }

  Future<void> _persistFcmToken(String? token) async {
    final uid = _configuredUid;
    if (uid == null || token == null || token.isEmpty) return;

    final tokenId = base64Url.encode(utf8.encode(token)).replaceAll('=', '');
    await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('notification_tokens')
        .doc(tokenId)
        .set({
          'token': token,
          'platform': Platform.operatingSystem,
          // The UTC hour of this device's local 11 PM, when the server sends
          // the nightly silent push that records the day.
          'nightlyPushUtcHour': nightlyPushUtcHour(DateTime.now()),
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
  }

  Future<void> _removeCurrentFcmToken() async {
    final uid = _configuredUid;
    if (uid == null || kIsWeb) return;
    try {
      final token = await _firebaseMessaging.getToken();
      if (token == null || token.isEmpty) return;
      final tokenId = base64Url.encode(utf8.encode(token)).replaceAll('=', '');
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('notification_tokens')
          .doc(tokenId)
          .delete();
    } catch (error) {
      debugPrint(
        'NotificationService: Could not remove signed-out token: $error',
      );
    }
  }

  /// Show a local notification
  /// Used to display notifications when app is in foreground
  Future<void> showLocalNotification({
    int? notificationId,
    required String title,
    required String body,
    String? payload,
  }) async {
    if (kIsWeb) {
      debugPrint('NotificationService: Cannot show local notification on web');
      return;
    }

    const DarwinNotificationDetails iOSPlatformChannelSpecifics =
        DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
          presentBanner: true,
          presentList: true,
        );

    const NotificationDetails platformChannelSpecifics = NotificationDetails(
      iOS: iOSPlatformChannelSpecifics,
      android: AndroidNotificationDetails(
        'general',
        'General',
        importance: Importance.high,
        priority: Priority.high,
      ),
    );

    await _localNotificationsPlugin.show(
      notificationId ?? DateTime.now().millisecondsSinceEpoch ~/ 1000,
      title,
      body,
      platformChannelSpecifics,
      payload: payload,
    );

    // Record the impression so tap-through rate per notification type can be
    // computed against logNotificationTap. Parse the type/screen out of the
    // JSON payload when present.
    String? shownType;
    String? shownScreen;
    if (payload != null) {
      try {
        final data = jsonDecode(payload) as Map<String, dynamic>;
        shownType = data['type'] as String?;
        shownScreen = data['screen'] as String?;
      } catch (_) {}
    }
    AnalyticsService().logNotificationShown(
      notificationType: shownType ?? 'local',
      screen: shownScreen,
    );

    debugPrint('NotificationService: Local notification shown - $title');
  }

  /// Schedule a daily scan reminder notification.
  Future<void> scheduleDailyScanReminder({
    int hour = 9,
    int minute = 0,
    int notificationId = _dailyScanReminderBaseId,
  }) async {
    if (kIsWeb) {
      debugPrint(
        'NotificationService: Cannot schedule daily scan reminder on web',
      );
      return;
    }
    if (!_dailyScanRemindersEnabled) return;

    final now = tz.TZDateTime.now(tz.local);
    var scheduledTime = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day,
      hour,
      minute,
    );

    if (scheduledTime.isBefore(now)) {
      scheduledTime = scheduledTime.add(const Duration(days: 1));
    }

    const DarwinNotificationDetails iOSDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      presentBanner: true,
      presentList: true,
    );

    const NotificationDetails notificationDetails = NotificationDetails(
      iOS: iOSDetails,
      android: AndroidNotificationDetails(
        'scan_reminders',
        'Daily scan reminders',
      ),
    );

    try {
      await _localNotificationsPlugin.zonedSchedule(
        notificationId,
        'Time for your daily scan',
        'Take a quick heart rate scan to keep your stress insights updated',
        scheduledTime,
        notificationDetails,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: DateTimeComponents.time,
        payload: '{"screen": "scan", "type": "daily_scan_reminder"}',
      );
    } on PlatformException catch (error) {
      // iOS refuses to schedule while notifications are denied.
      debugPrint('Daily scan reminder not scheduled: $error');
      return;
    }

    debugPrint(
      'NotificationService: Daily scan reminder $notificationId scheduled for '
      '$scheduledTime',
    );
  }

  /// Replaces the scheduled wind-down reminders with [reminders] (the first
  /// [_maxWindDownReminders]); any already past are skipped.
  Future<void> scheduleWindDownReminders(
    List<({DateTime at, String body})> reminders,
  ) async {
    if (kIsWeb) return;
    await cancelWindDownReminders();
    final now = DateTime.now();
    for (final (index, reminder)
        in reminders.take(_maxWindDownReminders).indexed) {
      if (!reminder.at.isAfter(now)) continue;
      try {
        await _localNotificationsPlugin.zonedSchedule(
          _windDownReminderBaseId + index,
          'Time to wind down',
          reminder.body,
          tz.TZDateTime.from(reminder.at, tz.local),
          const NotificationDetails(
            iOS: DarwinNotificationDetails(
              presentAlert: true,
              presentSound: true,
              presentBanner: true,
              presentList: true,
            ),
            android: AndroidNotificationDetails(
              'wind_down_reminders',
              'Wind-down reminders',
            ),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: '{"screen": "calendar", "type": "wind_down"}',
        );
      } on PlatformException catch (error) {
        // iOS refuses to schedule while notifications are denied.
        debugPrint('Wind-down reminder not scheduled: $error');
        return;
      }
    }
  }

  /// Replaces the scheduled check-in reminders with one at each of [times]
  /// (the first [_maxCheckInReminders]); any already past are skipped.
  Future<void> scheduleCheckInReminders(List<DateTime> times) async {
    if (kIsWeb) return;
    await cancelCheckInReminders();
    final now = DateTime.now();
    for (final (index, at) in times.take(_maxCheckInReminders).indexed) {
      if (!at.isAfter(now)) continue;
      try {
        await _localNotificationsPlugin.zonedSchedule(
          _checkInReminderBaseId + index,
          'How did you sleep?',
          "Two quick questions for today's Capacity.",
          tz.TZDateTime.from(at, tz.local),
          const NotificationDetails(
            iOS: DarwinNotificationDetails(
              presentAlert: true,
              presentSound: true,
              presentBanner: true,
              presentList: true,
            ),
            android: AndroidNotificationDetails(
              'check_in_reminders',
              'Check-in reminders',
            ),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: '{"screen": "home", "type": "check_in_reminder"}',
        );
      } on PlatformException catch (error) {
        debugPrint('Check-in reminder not scheduled: $error');
        return;
      }
    }
  }

  /// Sundays at 11 AM, repeating: the weekly review is ready.
  Future<void> scheduleWeeklyReviewReminder() async {
    if (kIsWeb) return;
    final now = tz.TZDateTime.now(tz.local);
    var at = tz.TZDateTime(
      tz.local,
      now.year,
      now.month,
      now.day + (7 - now.weekday % 7) % 7,
      11,
    );
    if (!at.isAfter(now)) at = at.add(const Duration(days: 7));
    try {
      await _localNotificationsPlugin.zonedSchedule(
        _weeklyReviewReminderId,
        'Your week in review',
        'What drained you, what helped, and a look at next week.',
        at,
        const NotificationDetails(
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentSound: true,
            presentBanner: true,
            presentList: true,
          ),
          android: AndroidNotificationDetails(
            'weekly_review_reminders',
            'Weekly review',
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
        payload: '{"screen": "my_day", "type": "weekly_review_reminder"}',
      );
    } on PlatformException catch (error) {
      debugPrint('Weekly review reminder not scheduled: $error');
    }
  }

  Future<void> cancelWeeklyReviewReminder() async {
    if (kIsWeb) return;
    await _localNotificationsPlugin.cancel(_weeklyReviewReminderId);
  }

  Future<void> cancelCheckInReminders() async {
    if (kIsWeb) return;
    for (var index = 0; index < _maxCheckInReminders; index++) {
      await _localNotificationsPlugin.cancel(_checkInReminderBaseId + index);
    }
  }

  Future<void> cancelWindDownReminders() async {
    if (kIsWeb) return;
    for (var index = 0; index < _maxWindDownReminders; index++) {
      await _localNotificationsPlugin.cancel(_windDownReminderBaseId + index);
    }
  }

  /// Cancel the daily scan reminder notification.
  Future<void> cancelDailyScanReminder() async {
    if (kIsWeb) return;

    for (var index = 0; index < _maxDailyScanReminders; index++) {
      await _localNotificationsPlugin.cancel(_dailyScanReminderBaseId + index);
    }
    debugPrint('NotificationService: Daily scan reminder canceled');
  }

  /// Schedule a check-in when today's final calendar event ends.
  Future<void> scheduleCalendarCheckIn(DateTime eventEnd) async {
    if (kIsWeb) return;

    _lastCalendarEventEnd = eventEnd;
    if (!_calendarCheckInReminderEnabled) {
      await cancelCalendarCheckIn();
      return;
    }

    await _localNotificationsPlugin.cancel(_calendarCheckInReminderId);

    final scheduledTime = tz.TZDateTime.from(eventEnd, tz.local);
    if (!scheduledTime.isAfter(tz.TZDateTime.now(tz.local))) {
      debugPrint('NotificationService: Final calendar event has already ended');
      return;
    }

    const notificationDetails = NotificationDetails(
      android: AndroidNotificationDetails(
        'calendar_check_in',
        'Calendar check-ins',
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        presentBanner: true,
        presentList: true,
      ),
    );

    try {
      await _localNotificationsPlugin.zonedSchedule(
        _calendarCheckInReminderId,
        'Time for your daily check-in',
        'Your calendar is clear. Check in with Vivordo about your day.',
        scheduledTime,
        notificationDetails,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: '{"screen": "ai_chat", "type": "calendar_check_in"}',
      );
    } on PlatformException catch (error) {
      // iOS refuses to schedule while notifications are denied.
      debugPrint('Calendar check-in not scheduled: $error');
      return;
    }

    debugPrint(
      'NotificationService: Calendar check-in scheduled for $scheduledTime',
    );
  }

  Future<void> cancelCalendarCheckIn() async {
    if (kIsWeb) return;
    await _localNotificationsPlugin.cancel(_calendarCheckInReminderId);
  }

  Future<void> cancelPriorityReminders() async {
    if (kIsWeb) return;
    await _priorityOperations;
    for (final request
        in await _localNotificationsPlugin.pendingNotificationRequests()) {
      if (request.payload?.contains('priority_reminder') == true) {
        await _localNotificationsPlugin.cancel(request.id);
      }
    }
  }

  Future<void> updatePriorityReminder({
    required String path,
    required String title,
    required DateTime? time,
  }) {
    final operation = _priorityOperations.then(
      (_) => _updatePriorityReminder(path: path, title: title, time: time),
    );
    _priorityOperations = operation.catchError((Object error) {
      debugPrint('Priority reminder scheduling failed: $error');
    });
    return operation;
  }

  Future<void> _updatePriorityReminder({
    required String path,
    required String title,
    required DateTime? time,
  }) async {
    if (kIsWeb) return;
    final id = priorityNotificationId(path);
    await _localNotificationsPlugin.cancel(id);
    if (_configuredUid != path.split('/')[1]) return;
    if (time == null || !time.isAfter(DateTime.now())) return;
    // Leave room for scan/check-in reminders within iOS's pending limit.
    final pending =
        (await _localNotificationsPlugin.pendingNotificationRequests())
            .where(
              (request) =>
                  request.payload?.contains('priority_reminder') == true,
            )
            .toList();
    if (pending.length >= 40) {
      int scheduledAt(PendingNotificationRequest request) =>
          (jsonDecode(request.payload!) as Map)['scheduledAt'] as int? ?? 0;
      pending.sort((a, b) => scheduledAt(b).compareTo(scheduledAt(a)));
      if (scheduledAt(pending.first) <= time.millisecondsSinceEpoch) return;
      await _localNotificationsPlugin.cancel(pending.first.id);
    }
    try {
      await _localNotificationsPlugin.zonedSchedule(
        id,
        'Priority reminder',
        title,
        tz.TZDateTime.from(time, tz.local),
        const NotificationDetails(
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentSound: true,
          ),
          android: AndroidNotificationDetails(
            'priority_reminders',
            'Priority reminders',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: jsonEncode({
          'screen': 'calendar',
          'type': 'priority_reminder',
          'scheduledAt': time.millisecondsSinceEpoch,
        }),
      );
    } on PlatformException catch (error) {
      // iOS refuses to schedule while notifications are denied.
      debugPrint('Priority reminder not scheduled: $error');
    }
  }

  /// Get the current FCM token
  Future<String?> getToken() async {
    if (kIsWeb) return null;
    return await _firebaseMessaging.getToken();
  }

  /// Subscribe to a topic
  Future<void> subscribeToTopic(String topic) async {
    if (kIsWeb) return;
    await _firebaseMessaging.subscribeToTopic(topic);
    debugPrint('NotificationService: Subscribed to topic: $topic');
  }

  /// Unsubscribe from a topic
  Future<void> unsubscribeFromTopic(String topic) async {
    if (kIsWeb) return;
    await _firebaseMessaging.unsubscribeFromTopic(topic);
    debugPrint('NotificationService: Unsubscribed from topic: $topic');
  }
}
