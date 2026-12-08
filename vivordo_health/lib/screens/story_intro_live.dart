import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/cupertino.dart';

import '../src/services/calendar_service.dart';
import '../src/services/health_service.dart';
import '../src/services/outlook_calendar_service.dart';
import '../src/utils/day_key.dart';
import '../src/utils/server_capacity.dart';
import '../widgets/apple_ui.dart';
import '../widgets/outlook_connect.dart';
import 'onboarding_flow_screen.dart' show kOnboardingVersion;
import 'story_intro_screen.dart';

/// [StoryIntroScreen] as the app's onboarding: the real Health permission,
/// today's real Capacity when it's ready, a real calendar link, and the
/// onboarding saved as done at the end ([onFinished], then the paywall).
class LiveStoryIntro extends StatelessWidget {
  const LiveStoryIntro({
    super.key,
    required this.uid,
    required this.onFinished,
  });

  final String uid;
  final Future<void> Function() onFinished;

  DocumentReference<Map<String, dynamic>> get _user =>
      FirebaseFirestore.instance.collection('users').doc(uid);

  Future<bool> _health() async {
    try {
      if (!await HealthService().ensureHealthAuthorization()) return false;
      // Records consent and starts the import that today's Capacity needs.
      unawaited(HealthService().enableAll());
      return true;
    } catch (error) {
      debugPrint('Intro Health connect failed: $error');
      return false;
    }
  }

  /// Today's Capacity once the server has scored the import.
  // ponytail: gives up after 12 s and the intro stays on its sample; show
  // it arriving late if first imports usually take longer.
  Future<int?> _capacity() async {
    final now = DateTime.now();
    try {
      return await _user
          .collection('scores_daily')
          .where(
            FieldPath.documentId,
            isGreaterThanOrEqualTo: localDayKey(
              now.subtract(const Duration(days: 90)),
            ),
          )
          .snapshots()
          .map(
            (snapshot) => serverCapacityFor({
              for (final doc in snapshot.docs) doc.id: doc.data(),
            }, localDayKey(now))?.score,
          )
          .firstWhere((score) => score != null)
          .timeout(const Duration(seconds: 12));
    } catch (error) {
      debugPrint('Intro Capacity not ready: $error');
      return null;
    }
  }

  Future<bool> _calendar(BuildContext context) async {
    var outlook = false;
    if (OutlookCalendarService.enabled) {
      final pick = await showCupertinoModalPopup<bool>(
        context: context,
        builder: (sheet) => CupertinoActionSheet(
          title: const Text('Which calendar?'),
          actions: [
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(sheet, false),
              child: const Text('Google Calendar'),
            ),
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(sheet, true),
              child: const Text('Outlook'),
            ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(sheet),
            child: const Text('Cancel'),
          ),
        ),
      );
      if (pick == null || !context.mounted) return false;
      outlook = pick;
    }
    try {
      if (outlook) return await connectOutlook(context);
      final today = DateTime.now();
      await CalendarService.connectAndGetWeekEvents(
        DateTime(today.year, today.month, today.day - (today.weekday - 1)),
      );
      return CalendarService.connectionNotifier.value;
    } catch (error) {
      debugPrint('Intro calendar connect failed: $error');
      return false;
    }
  }

  Future<void> _finish(BuildContext context) async {
    try {
      await _user.set({
        'onboardingVersion': kOnboardingVersion,
        'onboardingCompleted': true,
        'onboardingCompletedAt': FieldValue.serverTimestamp(),
        // Home offers the rest of setup until it's done or dismissed.
        'setupPending': true,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      // The last 90 days, with the calendar if one was linked.
      unawaited(HealthService().syncWithHistory(recent: false, calendar: true));
      await onFinished();
    } catch (error) {
      debugPrint('Intro finish failed: $error');
      if (context.mounted) {
        showToast(
          context,
          "Couldn't save. Check your connection and try again.",
          kind: ToastKind.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => StoryIntroScreen(
    connectHealth: _health,
    todayCapacity: _capacity,
    connectCalendar: () => _calendar(context),
    endsAtPaywall: true,
    onDone: () => unawaited(_finish(context)),
  );
}
