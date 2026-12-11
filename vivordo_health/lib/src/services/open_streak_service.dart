import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:vivordo_health/src/utils/day_key.dart';

/// Days in a row that earn a popup; after a year, every further year.
const openStreakMilestones = [3, 7, 14, 30, 60, 100, 180, 365];

/// `users/{uid}.openStreak` after opening the app on [today] (a localDayKey).
/// The next day adds one, a missed day starts again at 1 (and its milestones
/// can be celebrated again), and the same day or an earlier one (flying west
/// over midnight) changes nothing.
Map<String, Object> nextOpenStreak(Map? saved, String today) {
  final lastDay = saved?['lastDay'] as String?;
  final current = (saved?['current'] as num?)?.toInt() ?? 0;
  final best = (saved?['best'] as num?)?.toInt() ?? 0;
  final celebrated = (saved?['celebrated'] as num?)?.toInt() ?? 0;
  final gap = lastDay == null
      ? null
      // As UTC dates, so a 23-hour daylight-saving day still counts as one.
      : _utcDay(today).difference(_utcDay(lastDay)).inDays;
  if (gap != null && gap <= 0 && current > 0) {
    return {
      'current': current,
      'best': best,
      'lastDay': lastDay!,
      'celebrated': celebrated,
    };
  }
  final next = gap == 1 ? current + 1 : 1;
  return {
    'current': next,
    'best': next > best ? next : best,
    'lastDay': today,
    'celebrated': gap == 1 ? celebrated : 0,
  };
}

DateTime _utcDay(String key) => DateTime.parse('${key}T00:00:00Z');

/// The biggest milestone this streak has reached and not yet celebrated.
int? openStreakMilestoneDue(Map streak) {
  final current = (streak['current'] as num?)?.toInt() ?? 0;
  final celebrated = (streak['celebrated'] as num?)?.toInt() ?? 0;
  final reached = [
    for (final m in openStreakMilestones)
      if (m <= current) m,
    // Every full year after the first.
    if (current >= 730) current ~/ 365 * 365,
  ];
  if (reached.isEmpty || reached.last <= celebrated) return null;
  return reached.last;
}

/// The milestone after [days], for "Next milestone".
int nextOpenStreakMilestone(int days) => openStreakMilestones.firstWhere(
  (m) => m > days,
  orElse: () => (days ~/ 365 + 1) * 365,
);

/// Counts the days in a row the app has been opened.
class OpenStreakService {
  OpenStreakService._();

  static DocumentReference<Map<String, dynamic>>? get _user {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null
        ? null
        : FirebaseFirestore.instance.collection('users').doc(uid);
  }

  /// Records today's open and returns a milestone to celebrate, if any.
  /// A transaction, so two devices opening at once count one day.
  static Future<int?> recordOpen() async {
    final user = _user;
    if (user == null) return null;
    try {
      return await FirebaseFirestore.instance.runTransaction((tx) async {
        final saved = (await tx.get(user)).data()?['openStreak'] as Map?;
        final next = nextOpenStreak(saved, localDayKey(DateTime.now()));
        if (!mapEquals(saved, next)) {
          tx.set(user, {'openStreak': next}, SetOptions(merge: true));
        }
        return openStreakMilestoneDue(next);
      });
    } catch (error) {
      debugPrint('Could not record the open streak: $error');
      return null;
    }
  }

  /// Marks [milestone] shown, so no other device shows it again.
  static Future<void> markCelebrated(int milestone) async {
    try {
      await _user?.set({
        'openStreak': {'celebrated': milestone},
      }, SetOptions(merge: true));
    } catch (error) {
      debugPrint('Could not save the streak milestone: $error');
    }
  }
}
