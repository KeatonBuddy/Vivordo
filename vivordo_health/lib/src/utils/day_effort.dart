import 'dart:math' as math;

import 'package:collection/collection.dart';

import '../services/calendar_cognitive_load_service.dart';
import '../services/hourly_calendar_load.dart';
import 'day_wrap_up.dart';
import 'home_day_load.dart';

/// Unknown events count as 30, as in the server's Effort (docs/scores.md §1).
const unknownEventRating = 30;

/// A rated calendar event or timed priority for the day's Effort card.
typedef EffortItem = ({
  CalendarCognitiveEvent event,
  CognitiveLoadScore score,

  /// A priority ticked off: counts as done in its whole slot, even if it's
  /// still ahead. Calendar events count as done only once they happen.
  bool done,

  /// An open priority: never counts as done, only as ahead.
  bool open,
});

/// One hour of Home's "Your Day's Effort" bars (0–100 each).
class EffortHour {
  const EffortHour({
    required this.start,
    required this.done,
    required this.ahead,
    required this.workout,
    required this.ticks,
  });

  final DateTime start;

  /// What happened (Effort), what's still planned (Demand), and workouts.
  final double done, ahead, workout;

  /// Untimed priorities ticked off in this hour.
  final int ticks;
}

/// The Demand My Day last showed, for Vivordo AI's context: only the phone can
/// calculate Demand, because it needs the device calendar.
({double demand, bool tomorrow, String headline, num? capacity, DateTime at})?
latestDemand;

/// The day's Effort card: bars from [from] to [until], Effort so far and
/// what's still ahead.
class DayEffort {
  const DayEffort({
    required this.hours,
    required this.soFar,
    required this.aheadMinutes,
    required this.aheadLevel,
    required this.nextStart,
    required this.demand,
    this.workoutSoFar = 0,
  });

  final List<EffortHour> hours;

  /// The in-app workouts' share of [soFar].
  final double workoutSoFar;

  /// Effort points so far today (mental + workouts), the same scale as the
  /// server's daily Effort.
  final double soFar;

  /// Planned minutes still ahead today and how heavy they are on average.
  final int aheadMinutes;
  final DayLoadLevel aheadLevel;

  /// When the next planned item starts, if one hasn't started yet.
  final DateTime? nextStart;

  /// Demand: Effort points still ahead today (docs/scores.md §2), on the
  /// same scale as Effort and Capacity's comparison.
  final double demand;
}

/// Calendar titles that are workouts: Demand forecasts their physical
/// Effort as well as the event itself.
final _workoutTitle = RegExp(
  r'\b(workout|gym|run|running|jog|hiit|spin|cycling|cycle|swim|yoga|pilates|'
  r'lift|lifting|training|crossfit|boxing|rowing|climb|climbing)\b',
  caseSensitive: false,
);

const _untimedPoints = {'light': 2, 'demanding': 6};

/// What an untimed priority of [effort] takes (light, moderate, demanding).
int untimedPriorityPoints(Object? effort) => _untimedPoints[effort] ?? 4;

/// In-app workout intensity in points per minute, as the server
/// (functions/effort.js `workoutIntensity`).
double workoutIntensity(String text) {
  final value = text.toLowerCase();
  if (RegExp(
    r'\b(run|running|sprint|hiit|interval|spin|cycling|rowing|swim|boxing|crossfit)',
  ).hasMatch(value)) {
    return 0.35;
  }
  if (RegExp(
    r'\b(walk|walking|yoga|stretch|mobility|pilates|cooldown)',
  ).hasMatch(value)) {
    return 0.1;
  }
  return 0.2;
}

CognitiveLoadScore _rated(CognitiveLoadScore score) => score.isKnown
    ? score
    : CognitiveLoadScore(
        eventId: score.eventId,
        score: unknownEventRating,
        category: 'estimate',
        reason: score.reason,
        usedAi: score.usedAi,
        confidence: 0.3,
      );

CalendarCognitiveEvent _clip(
  CalendarCognitiveEvent e, {
  DateTime? start,
  DateTime? end,
}) => CalendarCognitiveEvent(
  id: e.id,
  title: e.title,
  start: start ?? e.start,
  end: end ?? e.end,
);

/// Builds the day's Effort and Demand. Events count as done up to [now] and
/// as ahead after it; ticked-off priorities count as done in their slot;
/// open priorities only ahead. Effort so far adds untimed priorities ticked
/// off today ([untimedDone], at light 2 / moderate 4 / demanding 6) and the
/// elapsed part of [workouts]; Demand adds open untimed priorities
/// ([untimedOpen], their efforts) and workouts planned in the calendar. For
/// a whole day ahead (tomorrow), pass the day's start as [now].
DayEffort buildDayEffort({
  required DateTime now,
  required DateTime from,
  required DateTime until,
  required DateTime wrapUp,
  required List<EffortItem> items,
  List<({DateTime doneAt, Object? effort})> untimedDone = const [],
  List<Object?> untimedOpen = const [],
  List<({DateTime start, DateTime end, double intensity})> workouts = const [],
}) {
  // Only the day being built: Home passes a whole week of calendar events,
  // and a later day's 3 PM must not become today's "next 3 PM" or add to
  // today's Demand.
  items = [
    for (final item in items)
      if (item.event.end.isAfter(from) && item.event.start.isBefore(until))
        item,
  ];
  List<HourlyCalendarLoad> loads(
    Iterable<(CalendarCognitiveEvent, CognitiveLoadScore)> rated,
  ) {
    final list = rated.toList();
    return HourlyCalendarLoadCalculator.calculate(
      events: [for (final (e, _) in list) e],
      scores: [for (final (_, s) in list) s],
      from: from,
      until: until,
    );
  }

  final done = loads([
    for (final item in items)
      if (item.done)
        (item.event, _rated(item.score))
      else if (!item.open && item.event.start.isBefore(now))
        (
          item.event.end.isAfter(now)
              ? _clip(item.event, end: now)
              : item.event,
          _rated(item.score),
        ),
  ]);
  final ahead = loads([
    for (final item in items)
      if (!item.done && item.event.end.isAfter(now))
        (
          item.event.start.isBefore(now)
              ? _clip(item.event, start: now)
              : item.event,
          _rated(item.score),
        ),
  ]);

  final hours = <EffortHour>[];
  var soFar = 0.0;
  var workoutSoFar = 0.0;
  var demand = 0.0;
  for (var i = 0; i < done.length; i++) {
    final start = from.add(Duration(hours: i));
    final end = start.add(const Duration(hours: 1));
    // After-hours share of the hour by time, × 1.25 (display estimate; the
    // server's Effort is exact).
    final afterMinutes = end.isAfter(wrapUp)
        ? end
              .difference(wrapUp.isAfter(start) ? wrapUp : start)
              .inMinutes
              .clamp(0, 60)
        : 0;
    final doneLoad = done[i].score ?? 0;
    soFar += doneLoad * (1 + 0.25 * afterMinutes / 60) / 10;
    demand += (ahead[i].score ?? 0) * (1 + 0.25 * afterMinutes / 60) / 10;
    var workoutPoints = 0.0;
    for (final w in workouts) {
      final overlapStart = w.start.isAfter(start) ? w.start : start;
      final cutoff = [w.end, end, now].reduce((a, b) => a.isBefore(b) ? a : b);
      if (cutoff.isAfter(overlapStart)) {
        workoutPoints +=
            cutoff.difference(overlapStart).inSeconds / 60 * w.intensity;
      }
    }
    soFar += workoutPoints;
    workoutSoFar += workoutPoints;
    hours.add(
      EffortHour(
        start: start,
        done: doneLoad,
        ahead: ahead[i].score ?? 0,
        workout: math.min(100, workoutPoints * 10),
        ticks: untimedDone
            .where((p) => !p.doneAt.isBefore(start) && p.doneAt.isBefore(end))
            .length,
      ),
    );
  }
  for (final p in untimedDone) {
    soFar += untimedPriorityPoints(p.effort);
  }
  for (final effort in untimedOpen) {
    demand += untimedPriorityPoints(effort);
  }
  // Workouts planned in the calendar: their remaining minutes' physical
  // Effort, as the server will count them once they're logged.
  for (final item in items) {
    if (item.done ||
        !item.event.end.isAfter(now) ||
        !_workoutTitle.hasMatch(item.event.title)) {
      continue;
    }
    final start = item.event.start.isBefore(now) ? now : item.event.start;
    demand +=
        item.event.end.difference(start).inMinutes *
        workoutIntensity(item.event.title);
  }

  final aheadMinutes = ahead.fold<double>(0, (s, h) => s + h.occupiedMinutes);
  final aheadDemand = ahead.fold<double>(0, (s, h) => s + h.demand * 60);
  final upcoming = [
    for (final item in items)
      if (!item.done && item.event.start.isAfter(now)) item.event.start,
  ]..sort();
  return DayEffort(
    hours: hours,
    soFar: soFar,
    aheadMinutes: aheadMinutes.round(),
    aheadLevel: aheadMinutes == 0
        ? DayLoadLevel.none
        : dayLoadLevel(aheadDemand / aheadMinutes),
    nextStart: upcoming.firstOrNull,
    demand: demand,
    workoutSoFar: workoutSoFar,
  );
}

/// How a day's Demand sits against Capacity (docs/scores.md §2).
enum DemandFit { roomToSpare, full, over }

/// The whole day's plan as Demand, for planned-vs-actual history: every
/// timed item counts as ahead from the start of [day], ticked off or not,
/// and every untimed priority's effort ([untimed]) is added.
double plannedDemand({
  required DateTime day,
  required DateTime wrapUp,
  required List<EffortItem> items,
  required List<Object?> untimed,
}) {
  final start = DateTime(day.year, day.month, day.day);
  return buildDayEffort(
    now: start,
    from: start,
    until: DateTime(day.year, day.month, day.day + 1),
    wrapUp: wrapUp,
    items: [
      for (final item in items)
        (event: item.event, score: item.score, done: false, open: true),
    ],
    untimedOpen: untimed,
  ).demand;
}

/// Over when Demand is above Capacity, the same line the weekly review
/// uses for a heavy day; full within [_fullBand] below it; else room.
/// Demand runs lower than Capacity's 0-100, so a margin above Capacity
/// left even a packed day short of "over".
DemandFit demandFit(double demand, num capacity) => demand > capacity
    ? DemandFit.over
    : demand >= capacity - _fullBand
    ? DemandFit.full
    : DemandFit.roomToSpare;

const _fullBand = 25;

/// Today's Capacity as it stands (docs/scores.md §4): this morning's
/// Capacity is the day's budget, on the same points scale as Effort and
/// Demand. [left] is what Effort hasn't used yet; [byTonight] is what's
/// left once the plan still ahead (Demand) happens, below 0 when the plan
/// asks for more than you've got. The stored Capacity stays the morning's.
typedef CapacityLeft = ({
  int morning,
  double spent,
  double left,
  double booked,
  double byTonight,
  DemandFit fit,
});

/// What's left through the rest of today if the timed plan happens as
/// booked: now's [CapacityLeft.left], then the end of each hour that has
/// something booked, priced as [buildDayEffort] prices it. Widgets and the
/// Watch step through it between the app's updates. Untimed priorities
/// aren't in it: they have no time to land at, and open ones carry over in
/// the evening, so they only count in [CapacityLeft.byTonight].
List<({DateTime at, double left})> capacityLeftPath({
  required DayEffort day,
  required CapacityLeft live,
  required DateTime now,
  required DateTime wrapUp,
}) {
  final path = [(at: now, left: live.left)];
  var booked = 0.0;
  for (final hour in day.hours) {
    final end = hour.start.add(const Duration(hours: 1));
    if (!end.isAfter(now) || hour.ahead <= 0) continue;
    final afterMinutes = end.isAfter(wrapUp)
        ? end
              .difference(wrapUp.isAfter(hour.start) ? wrapUp : hour.start)
              .inMinutes
              .clamp(0, 60)
        : 0;
    booked += hour.ahead * (1 + 0.25 * afterMinutes / 60) / 10;
    path.add((at: end, left: live.left - booked));
  }
  return path;
}

/// One stretch of today's timed plan on the Capacity Live Activity's
/// timeline, with how draining it is: rest, light, moderate or heavy.
typedef CapacityBlock = ({
  String title,
  DateTime start,
  DateTime end,
  String level,
});

/// Today's events and timed priorities for the Capacity Live Activity, in
/// order. An unknown event is moderate, as it's priced ([unknownEventRating]).
List<CapacityBlock> capacityBlocks(List<EffortItem> items) => [
  for (final item in items)
    if (item.event.contributesToSchedule)
      (
        title: item.event.title,
        start: item.event.start,
        end: item.event.end,
        level: item.score.category == 'rest'
            ? 'rest'
            : !item.score.isKnown
            ? 'moderate'
            : switch (item.score.level) {
                CognitiveLoadLevel.low => 'light',
                CognitiveLoadLevel.moderate => 'moderate',
                CognitiveLoadLevel.high => 'heavy',
              },
      ),
]..sort((a, b) => a.start.compareTo(b.start));

/// A day's timed plan as the server needs it to start the Capacity Live
/// Activity that morning without the app (functions/capacity_activity.js):
/// its [blocks], how much Capacity the booked hours have taken by the end
/// of each ([drops], running total) and its Demand. None of it depends on
/// the morning's Capacity, which the server adds.
typedef CapacityPlan = ({
  String day,
  List<CapacityBlock> blocks,
  List<({DateTime at, double booked})> drops,
  double demand,
});

/// [CapacityPlan] for the day that starts at [start] ([dayKey]).
CapacityPlan capacityPlan({
  required String dayKey,
  required DateTime start,
  required DateTime wrapUp,
  required List<EffortItem> items,
  List<Object?> untimedOpen = const [],
}) {
  final day = buildDayEffort(
    now: start,
    from: start,
    until: start.add(const Duration(days: 1)),
    wrapUp: wrapUp,
    items: items,
    untimedOpen: untimedOpen,
  );
  // The path from a Capacity of 0 is the booked total, negated.
  final path = capacityLeftPath(
    day: day,
    live: capacityLeft(morning: 0, effortSoFar: 0, demand: day.demand),
    now: start,
    wrapUp: wrapUp,
  );
  return (
    day: dayKey,
    blocks: capacityBlocks(items),
    drops: [for (final p in path.skip(1)) (at: p.at, booked: -p.left)],
    demand: day.demand,
  );
}

/// When the Capacity Live Activity should next read differently, for the
/// server to push while the app is closed (functions/capacity_activity.js):
/// each later step of [path] and each start or end among [blocks] after
/// [now], with what's left then.
List<({DateTime at, int left})> capacityPushSteps(
  List<({DateTime at, double left})> path,
  List<CapacityBlock> blocks,
  DateTime now,
) {
  final times = {
    for (final p in path.skip(1)) p.at,
    for (final b in blocks) ...[b.start, b.end],
  }.where((t) => t.isAfter(now)).toList()..sort();
  return [
    // ponytail: 60 pushes a day at most; a busier plan than that loses its
    // evening updates until the app is next opened.
    for (final t in times.take(60))
      (
        at: t,
        left: math.max(
          0,
          path
              .lastWhere((p) => !p.at.isAfter(t), orElse: () => path.first)
              .left
              .round(),
        ),
      ),
  ];
}

CapacityLeft capacityLeft({
  required int morning,
  required double effortSoFar,
  required double demand,
}) {
  final left = morning - effortSoFar;
  return (
    morning: morning,
    spent: effortSoFar,
    left: left,
    booked: demand,
    byTonight: left - demand,
    fit: demandFit(demand, left),
  );
}

/// Today's activity Effort so far, by the server's rules (physicalLoad in
/// functions/effort.js): in-app workouts plus Health exercise minutes × 0.2,
/// else active calories above the usual ÷ 50; or [stepPoints] when that's
/// bigger; capped at 25. Whatever Health has recorded has already
/// happened, so this is the activity "by now".
double physicalSoFar({
  required double workoutPoints,
  double? healthMinutes,
  double? calories,
  double? usualCalories,
  List<Object?>? stepsByHour,
  List<Object?>? usualStepsByHour,
}) {
  final exercise = workoutPoints + (healthMinutes ?? 0) * 0.2;
  final points = exercise > 0
      ? exercise
      : calories != null && usualCalories != null
      ? math.max(0.0, calories - usualCalories) / 50
      : 0.0;
  return math.min(
    25.0,
    math.max(points, stepPoints(stepsByHour, usualStepsByHour)),
  );
}

/// Effort points from steps above your usual by each hour, 2 per 1,000,
/// as functions/effort.js stepPoints: once spent they stay spent, even when
/// the usual catches up later. [usualByHour] is the server's
/// `effort.usualStepsByHour` (running totals); 0 without it.
double stepPoints(List<Object?>? byHour, List<Object?>? usualByHour) {
  bool valid(List<Object?>? v) =>
      v != null && v.length == 24 && v.every((x) => x is num && x >= 0);
  if (!valid(byHour) || !valid(usualByHour)) return 0;
  var steps = 0.0;
  var points = 0.0;
  for (var h = 0; h < 24; h++) {
    steps += byHour![h]! as num;
    points = math.max(points, (steps - (usualByHour![h]! as num)) * 0.002);
  }
  return points;
}

/// Your usual Effort by this time of day, the median of earlier days'
/// running totals (`effort.byHour` from the server, keyed by day), or null
/// while still learning. Weekdays are compared with weekdays and weekends
/// with weekends once there are [_sameKindDays] of that kind; until then
/// all days, once there are 14.
double? usualEffortByNow({
  required DateTime now,
  required Map<DateTime, List<num>> pastByHour,
}) {
  final hour = now.hour;
  final fraction = now.minute / 60;
  List<double> byNow(Iterable<List<num>> days) => [
    for (final day in days)
      if (day.length > hour)
        (hour == 0 ? 0 : day[hour - 1].toDouble()) +
            (day[hour] - (hour == 0 ? 0 : day[hour - 1])) * fraction,
  ]..sort();
  bool weekend(DateTime d) => d.weekday >= DateTime.saturday;
  final sameKind = byNow([
    for (final MapEntry(:key, :value) in pastByHour.entries)
      if (weekend(key) == weekend(now)) value,
  ]);
  final all = byNow(pastByHour.values);
  final usualByNow = sameKind.length >= _sameKindDays ? sameKind : all;
  if (usualByNow.length < (identical(usualByNow, all) ? 14 : _sameKindDays)) {
    return null;
  }
  final mid = usualByNow.length ~/ 2;
  return usualByNow.length.isOdd
      ? usualByNow[mid]
      : (usualByNow[mid - 1] + usualByNow[mid]) / 2;
}

/// "So far" on Home as a word: today's Effort against
/// [usualEffortByNow] (docs/scores.md §3).
String effortSoFarWord({
  required double soFar,
  required DateTime now,
  required Map<DateTime, List<num>> pastByHour,
}) {
  final usual = usualEffortByNow(now: now, pastByHour: pastByHour);
  if (usual == null) return 'Still learning your usual';
  // A margin of 20% and at least 2 points, so a quiet morning isn't
  // "heavier" over a point or two.
  if (soFar > usual * 1.2 + 2) return 'Heavier than usual';
  if (soFar < usual * 0.8 - 2) return 'Lighter than usual';
  return 'About usual';
}

/// Days of the same kind (weekday or weekend) "So far" needs to compare
/// like with like; Home's 28-day window holds 8 weekend days.
const _sameKindDays = 8;

/// What one event adds on its own, start to finish: its Demand before it
/// happens and its Effort after (the same points). Back-to-backs and
/// overlaps with other events aren't counted here.
double eventPoints(
  CalendarCognitiveEvent event,
  CognitiveLoadScore score, {
  int wrapUpMinutes = kDefaultDayWrapUpMinutes,
}) {
  final day = DateTime(event.start.year, event.start.month, event.start.day);
  return buildDayEffort(
    now: day,
    from: day,
    until: DateTime(day.year, day.month, day.day + 1),
    wrapUp: day.add(Duration(minutes: wrapUpMinutes)),
    items: [(event: event, score: score, done: false, open: false)],
  ).demand;
}

/// What heart rate made of a finished event (the server's
/// `effort.heartFactors`, functions/heart_effort.js): its rating × [factor],
/// or as planned when [factor] is null. [reason]: up, calm, usual, thin
/// (too few readings), no-usual, exercise. [above] of [readings] readings
/// ran above your usual; [minutes] is the event's length.
typedef HeartFactor = ({
  DateTime start,
  DateTime end,
  double? factor,
  String reason,
  int above,
  int readings,
  int minutes,
});

/// Reads `effort.heartFactors`; skips anything malformed.
List<HeartFactor> heartFactorsFrom(Object? raw) => [
  if (raw is List)
    for (final h in raw)
      if (h case {
        'start': final num start,
        'end': final num end,
        'reason': final String reason,
      })
        (
          start: DateTime.fromMillisecondsSinceEpoch(start.toInt()),
          end: DateTime.fromMillisecondsSinceEpoch(end.toInt()),
          factor: (h['factor'] as num?)?.toDouble(),
          reason: reason,
          above: (h['above'] as num?)?.toInt() ?? 0,
          readings: (h['readings'] as num?)?.toInt() ?? 0,
          minutes: (h['minutes'] as num?)?.toInt() ?? 0,
        ),
];

/// The factor stored for the event at [start]–[end], if any.
HeartFactor? heartFactorFor(
  DateTime start,
  DateTime end,
  List<HeartFactor> factors,
) => factors.firstWhereOrNull((h) => h.start == start && h.end == end);

/// [items] with each finished event's rating × its heart rate factor, as
/// the server counts it (unknown events from 30; rounded, at most 100).
/// Priorities and events without a factor are unchanged.
List<EffortItem> withHeartFactors(
  List<EffortItem> items,
  List<HeartFactor> factors,
) {
  if (factors.isEmpty) return items;
  return [
    for (final item in items)
      if (heartFactorFor(item.event.start, item.event.end, factors)?.factor
          case final factor? when item.score.category != 'priority')
        (
          event: item.event,
          score: CognitiveLoadScore(
            eventId: item.score.eventId,
            score: math.min(100, (_rated(item.score).score * factor).round()),
            category: item.score.isKnown ? item.score.category : 'estimate',
            reason: item.score.reason,
            usedAi: item.score.usedAi,
            confidence: item.score.isKnown ? item.score.confidence : 0.3,
            chosen: item.score.chosen,
          ),
          done: item.done,
          open: item.open,
        )
      else
        item,
  ];
}
