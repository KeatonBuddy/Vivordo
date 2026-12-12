import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import 'calendar_service.dart';

/// The morning brief (`preferences.morningBrief`, switched on at 7 AM for
/// anyone with Google Calendar connected unless they turn it off, and in
/// Settings): a push at the chosen time with today's events and priorities,
/// sent by the server (functions/morning_brief.js), which reads Google
/// Calendar itself so the brief is current when it arrives.
class MorningBrief {
  MorningBrief._();

  /// 7 AM.
  static const defaultMinutes = 7 * 60;

  static DocumentReference<Map<String, dynamic>>? get _user {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null
        ? null
        : FirebaseFirestore.instance.collection('users').doc(uid);
  }

  /// Turns the brief on at [minutes] after midnight, or off. Turning it on
  /// with Google Calendar connected also lets the server read the calendar
  /// if it can't yet; false means that failed, so the brief will leave out
  /// events.
  static Future<bool> setEnabled(bool enabled, {required int minutes}) async {
    final user = _user;
    if (user == null) return true;
    await user.update({
      'preferences.morningBrief': {
        'enabled': enabled,
        'minutes': minutes,
        'timeZone': await _timeZone(),
      },
    });
    if (!enabled || !await CalendarService.hasCalendarAccess()) return true;
    // Usually linked already, when Calendar was connected.
    final linked = (await user.get()).data()?['calendarServerLinked'] == true;
    return linked || await CalendarService.linkServerAccess();
  }

  /// Turns the brief on at 7 AM unless the user has already chosen; called
  /// once the server can read their calendar, so it has events to brief.
  static Future<void> enableByDefault([
    DocumentReference<Map<String, dynamic>>? user,
  ]) async {
    user ??= _user;
    if (user == null) return;
    final prefs = (await user.get()).data()?['preferences'];
    if (prefs is Map && prefs['morningBrief'] != null) return;
    await user.set({
      'preferences': {
        'morningBrief': {
          'enabled': true,
          'minutes': defaultMinutes,
          'timeZone': await _timeZone(),
        },
      },
    }, SetOptions(merge: true));
  }

  /// At launch: turns the brief on for calendars connected before it
  /// existed, unless the user has chosen. It doesn't give the server
  /// calendar access, since that can show a Google sheet; until they
  /// reconnect, the brief goes without events. [user] is the user document.
  static Future<void> catchUp(Map<String, dynamic>? user) async {
    final prefs = user?['preferences'];
    if (prefs is Map && prefs['morningBrief'] != null) return;
    if (await CalendarService.hasCalendarAccess()) await enableByDefault();
  }

  static Future<void> setTime(int minutes) async {
    await _user?.update({'preferences.morningBrief.minutes': minutes});
  }

  /// Keeps the saved time zone the phone's, so the brief follows travel.
  static Future<void> syncTimeZone(Map? preferences) async {
    final brief = preferences?['morningBrief'];
    if (brief is! Map || brief['enabled'] != true) return;
    final zone = await _timeZone();
    if (zone != brief['timeZone']) {
      await _user?.update({'preferences.morningBrief.timeZone': zone});
    }
  }

  static Future<String> _timeZone() async {
    try {
      return (await FlutterTimezone.getLocalTimezone()).identifier;
    } catch (error) {
      debugPrint('Morning brief time zone unknown: $error');
      return 'UTC';
    }
  }
}
