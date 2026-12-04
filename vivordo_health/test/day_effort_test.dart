import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/services/calendar_cognitive_load_service.dart';
import 'package:vivordo_health/src/utils/day_effort.dart';
import 'package:vivordo_health/src/utils/home_day_load.dart';

void main() {
  DateTime at(int hour, [int minute = 0]) =>
      DateTime(2026, 10, 1, hour, minute);
  EffortItem item(
    String id,
    DateTime start,
    DateTime end,
    int? rating, {
    bool done = false,
    bool open = false,
  }) => (
    event: CalendarCognitiveEvent(id: id, title: id, start: start, end: end),
    score: CognitiveLoadScore(
      eventId: id,
      score: rating ?? 0,
      category: rating == null ? 'unknown' : 'collaboration',
      reason: '',
      usedAi: false,
      confidence: rating == null ? 0 : 0.85,
    ),
    done: done,
    open: open,
  );
  DayEffort build(
    DateTime now,
    List<EffortItem> items, {
    List<({DateTime doneAt, Object? effort})> untimedDone = const [],
    List<({DateTime start, DateTime end, double intensity})> workouts =
        const [],
  }) => buildDayEffort(
    now: now,
    from: at(8),
    until: at(22),
    wrapUp: at(17),
    items: items,
    untimedDone: untimedDone,
    workouts: workouts,
  );

  test('items on other days are ignored (Home loads a week of events)', () {
    // Tomorrow's 3 PM meeting and gym session must not become today's
    // "next 3 PM" or add to today's Demand.
    final tomorrow = at(15).add(const Duration(days: 1));
    final effort = build(at(16, 30), [
      item('today', at(10), at(11), 40),
      item('meeting', tomorrow, tomorrow.add(const Duration(hours: 1)), 40),
      item(
        'gym',
        tomorrow.add(const Duration(hours: 2)),
        tomorrow.add(const Duration(hours: 3)),
        40,
      ),
    ]);
    expect(effort.nextStart, isNull);
    expect(effort.aheadMinutes, 0);
    expect(effort.demand, 0);
  });

  test('an event in progress is done up to now and ahead after it', () {
    final effort = build(at(9, 30), [item('meeting', at(9), at(10), 40)]);
    final nine = effort.hours[1];
    expect(nine.done, 20, reason: '30 min × 40 / 60');
    expect(nine.ahead, 20);
    expect(effort.soFar, 2);
    expect(effort.aheadMinutes, 30);
    expect(effort.aheadLevel, DayLoadLevel.focused);
  });

  test('ticked-off priorities fill their slot; open ones are only ahead', () {
    final effort = build(at(9), [
      item('done early', at(15), at(16), 75, done: true),
      item('open', at(11), at(12), 45, open: true),
      item('missed', at(8), at(9), 45, open: true),
    ]);
    expect(effort.hours[7].done, 75, reason: '3 PM, done early');
    expect(effort.hours[7].ahead, 0);
    expect(effort.hours[3].ahead, 45, reason: '11 AM, still planned');
    expect(effort.hours[0].done, 0, reason: 'an open priority never counts');
    expect(effort.hours[0].ahead, 0, reason: 'nor is its past slot ahead');
    expect(effort.nextStart, at(11));
  });

  test('unknown events count as 30, as on the server', () {
    final effort = build(at(12), [item('Busy', at(10), at(11), null)]);
    expect(effort.hours[2].done, 30);
  });

  test('untimed priorities tick their hour; workouts get their own bar', () {
    final effort = build(
      at(19),
      const [],
      untimedDone: [(doneAt: at(10, 20), effort: 'demanding')],
      workouts: [(start: at(18), end: at(18, 45), intensity: 0.35)],
    );
    expect(effort.hours[2].ticks, 1);
    expect(effort.hours[10].workout, 100, reason: '15.75 points, capped');
    expect(effort.soFar, closeTo(6 + 45 * 0.35, 0.01));
    expect(effort.aheadLevel, DayLoadLevel.none);
  });

  test('so far is a word against the usual by this time of day', () {
    // Usual: 2 points an hour from 9 AM, so 4 by 11 AM.
    final usualDay = [for (var h = 0; h < 24; h++) h < 9 ? 0 : (h - 8) * 2];
    Map<DateTime, List<num>> days(int count, List<num> Function(DateTime) of) =>
        {
          for (var i = 1; i <= count; i++)
            at(0).subtract(Duration(days: i)): of(
              at(0).subtract(Duration(days: i)),
            ),
        };
    final past = days(14, (_) => usualDay);
    String word(double soFar) =>
        effortSoFarWord(soFar: soFar, now: at(11), pastByHour: past);
    expect(word(4), 'About usual');
    // The number behind the word, shown as the tick in numbers view.
    expect(usualEffortByNow(now: at(11), pastByHour: past), 4);
    expect(usualEffortByNow(now: at(11, 30), pastByHour: past), 5);
    expect(
      usualEffortByNow(now: at(11), pastByHour: days(6, (_) => usualDay)),
      isNull,
    );
    expect(word(9), 'Heavier than usual');
    expect(word(0), 'Lighter than usual');
    // 13 days: 9 weekdays is enough to compare weekdays with weekdays.
    expect(
      effortSoFarWord(
        soFar: 9,
        now: at(11),
        pastByHour: days(13, (_) => usualDay),
      ),
      'Heavier than usual',
    );
    expect(
      effortSoFarWord(
        soFar: 9,
        now: at(11),
        pastByHour: days(6, (_) => usualDay),
      ),
      'Still learning your usual',
    );
  });

  test('Demand against Capacity: over above it, full within 25 below', () {
    // The packed 9 AM-8 PM workday from the insight check.
    expect(demandFit(64.3, 58), DemandFit.over);
    expect(demandFit(64.3, 88), DemandFit.full);
    expect(demandFit(21.6, 76), DemandFit.roomToSpare);
    expect(demandFit(58, 58), DemandFit.full);
  });

  test('activity so far follows the server: minutes, else calories', () {
    // A 45-minute run (15.75) plus 30 Health minutes (6).
    expect(
      physicalSoFar(workoutPoints: 15.75, healthMinutes: 30),
      closeTo(21.75, 1e-9),
    );
    // No exercise: calories above the usual ÷ 50, none without a usual.
    expect(
      physicalSoFar(workoutPoints: 0, calories: 900, usualCalories: 500),
      8,
    );
    expect(physicalSoFar(workoutPoints: 0, calories: 900), 0);
    // Capped like the server.
    expect(physicalSoFar(workoutPoints: 0, healthMinutes: 300), 25);
  });

  // Same numbers as functions/test/effort.test.js (server parity).
  test('steps above the usual by now count, stay spent, and never stack', () {
    List<int> hours(Map<int, int> pairs) =>
        List.generate(24, (h) => pairs[h] ?? 0);
    var sum = 0;
    final usual = [
      for (final x in hours({for (var h = 8; h < 20; h++) h: 500})) sum += x,
    ];
    // A 5,000-step walk at 10 AM, then a quiet afternoon: 10, kept.
    final today = hours({8: 500, 9: 500, 10: 5500});
    expect(stepPoints(today, usual), closeTo(10, 1e-9));
    expect(stepPoints(hours({8: 500, 9: 500}), usual), 0);
    expect(stepPoints(today, null), 0);
    expect(
      physicalSoFar(
        workoutPoints: 0,
        stepsByHour: today,
        usualStepsByHour: usual,
      ),
      closeTo(10, 1e-9),
    );
    // A run's own minutes (20) beat its steps: the bigger one, not both.
    expect(
      physicalSoFar(
        workoutPoints: 0,
        healthMinutes: 100,
        stepsByHour: today,
        usualStepsByHour: usual,
      ),
      20,
    );
  });

  test('so far compares a weekday with weekdays, not quiet weekends', () {
    // Weekdays: 8 points by 11 AM. Weekends: nothing.
    final busy = [for (var h = 0; h < 24; h++) h < 9 ? 0 : (h - 8) * 4];
    final quiet = List<num>.filled(24, 0);
    final past = {
      for (var i = 1; i <= 28; i++)
        if (at(0).subtract(Duration(days: i)) case final d)
          d: d.weekday >= DateTime.saturday ? quiet : busy,
    };
    // at(0) is a weekday: 8 by 11 AM is its usual, not "heavier".
    expect(at(0).weekday, lessThan(DateTime.saturday));
    expect(
      effortSoFarWord(soFar: 8, now: at(11), pastByHour: past),
      'About usual',
    );
    expect(workoutIntensity('Morning Run'), 0.35);
    expect(workoutIntensity('Workout Legs'), 0.2);
  });

  test('Demand is what is still ahead, on the Effort scale', () {
    final effort = buildDayEffort(
      now: at(9, 30),
      from: at(8),
      until: at(22),
      wrapUp: at(17),
      items: [
        item('meeting', at(9), at(10), 40),
        item('presentation', at(14), at(15), 75),
        item('dinner', at(18), at(19), 20),
        item('Gym', at(7), at(8), 15),
        item('Evening run', at(19), at(19, 30), 15),
      ],
      untimedOpen: ['light', null],
    );
    // 30 min of the meeting (2) + presentation (7.5) + dinner after hours
    // (2 × 1.25) + run event after hours (0.75 × 1.25) and its back-to-back
    // after dinner (0.5 × 1.25) plus the chain's ramp (37.5 / 600 × 1.25)
    // + untimed 2 + 4 + the run's physical 30 × 0.35. The gym is over.
    expect(
      effort.demand,
      closeTo(2 + 7.5 + 2.5 + 0.9375 + 0.625 + 0.078125 + 6 + 10.5, 0.01),
    );
  });

  test('capacityLeftPath steps down through the booked hours', () {
    final now = at(9);
    final day = buildDayEffort(
      now: now,
      from: at(8),
      until: at(22),
      wrapUp: at(17),
      items: [
        item('standup', at(10), at(11), 40),
        item('late call', at(17), at(18), 40),
      ],
      untimedOpen: const ['moderate'],
    );
    final live = capacityLeft(morning: 60, effortSoFar: 10, demand: day.demand);
    final path = capacityLeftPath(
      day: day,
      live: live,
      now: now,
      wrapUp: at(17),
    );
    expect(path.first, (at: now, left: 50.0));
    // The standup's hour, then the after-hours call (× 1.25).
    expect(path[1].at, at(11));
    expect(path[1].left, closeTo(46, 0.01));
    expect(path[2].at, at(18));
    expect(path[2].left, closeTo(41, 0.01));
    // The untimed priority (4) is only in tonight's value: nothing says
    // when, or whether, it happens.
    expect(path, hasLength(3));
    expect(live.byTonight, closeTo(37, 0.01));
    for (var i = 1; i < path.length; i++) {
      expect(path[i].at.isAfter(path[i - 1].at), isTrue);
    }
  });

  test('capacityBlocks rates the timed plan for the Live Activity', () {
    EffortItem typed(String id, int hour, String category, int score) => (
      event: CalendarCognitiveEvent(
        id: id,
        title: id,
        start: at(hour),
        end: at(hour + 1),
      ),
      score: CognitiveLoadScore(
        eventId: id,
        score: score,
        category: category,
        reason: '',
        usedAi: false,
        confidence: 0.85,
      ),
      done: false,
      open: false,
    );
    final blocks = capacityBlocks([
      typed('review', 14, 'high-consequence', 75),
      typed('lunch', 12, 'rest', 0),
      typed('errand', 9, 'routine', 15),
      typed('deep work', 15, 'focused-work', 55),
      item('mystery', at(11), at(12), null),
      item('zero length', at(13), at(13), 40),
    ]);
    expect(
      [for (final b in blocks) '${b.title}:${b.level}'],
      [
        'errand:light',
        'mystery:moderate',
        'lunch:rest',
        'review:heavy',
        'deep work:moderate',
      ],
    );
  });

  test('capacityPlan is the day without the morning Capacity', () {
    final plan = capacityPlan(
      dayKey: '2026-10-01',
      start: DateTime(2026, 10, 1),
      wrapUp: at(17),
      items: [
        item('standup', at(10), at(11), 40),
        item('late call', at(17), at(18), 40),
      ],
      untimedOpen: const ['moderate'],
    );
    expect(plan.day, '2026-10-01');
    expect([for (final b in plan.blocks) b.title], ['standup', 'late call']);
    // As capacityLeftPath prices them: 4, then 5 more after hours.
    expect([for (final d in plan.drops) d.at], [at(11), at(18)]);
    expect(plan.drops[0].booked, closeTo(4, 0.01));
    expect(plan.drops[1].booked, closeTo(9, 0.01));
    // Demand also has the untimed priority.
    expect(plan.demand, closeTo(13, 0.01));
  });

  test('capacityPushSteps lists each later change with what is left', () {
    final now = at(9, 30);
    final steps = capacityPushSteps(
      [
        (at: at(9), left: 50.0),
        (at: at(11), left: 46.4),
        (at: at(15), left: -3.0),
      ],
      [
        (title: 'past', start: at(8), end: at(9), level: 'light'),
        (title: 'standup', start: at(10), end: at(11), level: 'moderate'),
        (title: 'review', start: at(14), end: at(15), level: 'heavy'),
      ],
      now,
    );
    expect(
      [for (final s in steps) (s.at.hour, s.left)],
      // 11 is both a path step and a block end: one push. Never below 0.
      [(10, 50), (11, 46), (14, 46), (15, 0)],
    );
  });

  group('capacityLeft', () {
    test('spends the morning Capacity and books the rest of the day', () {
      final c = capacityLeft(morning: 72, effortSoFar: 31, demand: 23);
      expect(c.left, 41);
      expect(c.byTonight, 18);
      // 23 ahead against 41 left: within 25 of it, a full afternoon.
      expect(c.fit, DemandFit.full);
    });

    test('at wake it is the morning comparison', () {
      final c = capacityLeft(morning: 72, effortSoFar: 0, demand: 30);
      expect(c.left, 72);
      expect(c.fit, demandFit(30, 72));
    });

    test('a heavy morning makes a light afternoon too much', () {
      // The old comparison (20 against 58) said room to spare.
      final c = capacityLeft(morning: 58, effortSoFar: 50, demand: 20);
      expect(c.left, 8);
      expect(c.byTonight, -12);
      expect(c.fit, DemandFit.over);
      expect(demandFit(20, 58), DemandFit.roomToSpare);
    });
  });
}
