import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/services/open_streak_service.dart';

void main() {
  Map<String, Object> streak(
    int current,
    String lastDay, {
    int best = 0,
    int celebrated = 0,
  }) => {
    'current': current,
    'best': best < current ? current : best,
    'lastDay': lastDay,
    'celebrated': celebrated,
  };

  test('first open starts at 1', () {
    expect(nextOpenStreak(null, '2026-12-10'), {
      'current': 1,
      'best': 1,
      'lastDay': '2026-12-10',
      'celebrated': 0,
    });
  });

  test('the next day adds one, across a month end', () {
    final next = nextOpenStreak(streak(6, '2026-11-30'), '2026-12-01');
    expect(next['current'], 7);
    expect(next['best'], 7);
  });

  test('the same day or an earlier one changes nothing', () {
    final saved = streak(4, '2026-12-10', celebrated: 3);
    expect(nextOpenStreak(saved, '2026-12-10'), saved);
    expect(nextOpenStreak(saved, '2026-12-09'), saved);
  });

  test('a missed day restarts, keeps best and clears celebrated', () {
    final next = nextOpenStreak(
      streak(12, '2026-12-08', best: 40, celebrated: 7),
      '2026-12-10',
    );
    expect(next, {
      'current': 1,
      'best': 40,
      'lastDay': '2026-12-10',
      'celebrated': 0,
    });
  });

  test('daylight saving does not break the day count', () {
    // 2026-03-08 is a 23-hour day in North America.
    expect(nextOpenStreak(streak(2, '2026-03-08'), '2026-03-09')['current'], 3);
  });

  test('milestones due once, biggest unshown first', () {
    expect(openStreakMilestoneDue(streak(2, '')), isNull);
    expect(openStreakMilestoneDue(streak(3, '')), 3);
    expect(openStreakMilestoneDue(streak(3, '', celebrated: 3)), isNull);
    expect(openStreakMilestoneDue(streak(8, '', celebrated: 3)), 7);
    expect(openStreakMilestoneDue(streak(730, '', celebrated: 365)), 730);
    expect(openStreakMilestoneDue(streak(800, '', celebrated: 730)), isNull);
  });

  test('next milestone', () {
    expect(nextOpenStreakMilestone(7), 14);
    expect(nextOpenStreakMilestone(365), 730);
  });
}
