// Renders real app screens to PNG from a JSON spec: no simulator, no account.
// For marketing videos and mocks, so they always show the current widgets.
//
//   tool/screens/render.sh <spec.json> [out dir]
// (it passes --update-goldens, so the PNGs are always written, never compared)
//
// Not under test/, so a plain `flutter test` never runs it.
//
// Spec: {"theme": "light"|"dark", "device": {"width", "height", "ratio"},
//        "screens": [{"name": file name, "screen": one of _screens, ...}]}
// event_sheet takes: title, start (ISO, local), minutes, category and load
// (the event type and its points), repeats, calendar, scroll (points), and
// for the heart-rate card: usual [low, high, median] with lift or bpm [...],
// and heart {factor, reason, above, readings}: what the server's Effort made
// of its heart rate (functions/heart_effort.js).
// calendar_day takes: day (ISO date), events [{title, start "HH:mm", minutes}],
// scroll. daily_brief takes: morning, spent, booked, now "HH:mm", events,
// priorities, fix {title, saves}, and optionally headline, summary, footer.
// Example: tool/screens/example.json
// The picture has no status bar and nothing behind a sheet.
// A screen can be added here once it takes its data from the caller (as the
// event sheet does through EventSummarySources) instead of fetching it.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:vivordo_health/screens/month_calendar_screen.dart';
import 'package:vivordo_health/src/services/calendar_cognitive_load_service.dart';
import 'package:vivordo_health/src/utils/body_reaction.dart';
import 'package:vivordo_health/src/utils/daily_brief_analysis.dart';
import 'package:vivordo_health/src/utils/day_effort.dart';
import 'package:vivordo_health/src/utils/day_fixes.dart';
import 'package:vivordo_health/src/utils/heart_rate_history.dart';
import 'package:vivordo_health/src/utils/meeting_patterns.dart';
import 'package:vivordo_health/src/utils/my_day_alerts.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/widgets/calendar_event_summary_sheet.dart';
import 'package:vivordo_health/widgets/daily_brief_card.dart';
import 'package:vivordo_health/widgets/day_fixes_card.dart';

typedef Spec = Map<String, dynamic>;

/// Every font the app ships (DM Sans, Material and Cupertino icons): tests
/// draw boxes for text otherwise.
Future<void> _loadFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final family in manifest) {
    final loader = FontLoader(family['family'] as String);
    for (final font in family['fonts'] as List) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

double _quantile(List<double> sorted, double q) {
  final at = (sorted.length - 1) * q;
  return sorted[at.floor()] +
      (sorted[at.ceil()] - sorted[at.floor()]) * (at - at.floor());
}

/// "bpm": one reading a minute, or "lift": bpm above the usual median, drawn
/// as a rise, a hold and an ease (fixed wobble, so reruns match).
BodyReaction _reaction(Spec s, DateTime start, int minutes) {
  final usual = [for (final v in s['usual'] as List) (v as num).toDouble()];
  final (low, high, median) = (usual[0], usual[1], usual[2]);
  var seed = 7;
  double wobble() => ((seed = seed * 16807 % 2147483647) / 2147483647 - .5) * 5;
  final bpms = s['bpm'] != null
      ? [for (final v in s['bpm'] as List) (v as num).toDouble()]
      : [
          for (var i = 0; i < minutes; i++)
            (median +
                    (s['lift'] as num) *
                        (.55 + .6 * _ease((i / minutes * 1.25).clamp(0, 1))) +
                    wobble())
                .roundToDouble(),
        ];
  final sorted = [...bpms]..sort();
  final delta = _quantile(sorted, .5) - median;
  return BodyReaction(
    // ponytail: bands by bpm change only; bodyReactionFor also weighs your
    // usual spread. Pass real history through it if a screen shows the level.
    level: delta >= 15
        ? BodyReactionLevel.high
        : delta >= 7
        ? BodyReactionLevel.up
        : delta <= -4
        ? BodyReactionLevel.calm
        : BodyReactionLevel.steady,
    median: _quantile(sorted, .5),
    peak: _quantile(sorted, .9),
    usualLow: low,
    usualHigh: high,
    usualMedian: median,
    readings: bpms.length,
    samples: [
      for (final (i, bpm) in bpms.indexed)
        HeartRateHistoryReading(
          bpm: bpm,
          timestamp: start.add(Duration(minutes: i)),
        ),
    ],
  );
}

double _ease(num x) => pow(sin(pi * x), .6).toDouble();

/// The event sheet (Calendar or My Day, tap an event).
Future<void> _eventSheet(WidgetTester tester, Spec s) async {
  final start = DateTime.parse(s['start'] as String);
  final minutes = s['minutes'] as int;
  final end = start.add(Duration(minutes: minutes));
  final event = CalendarCognitiveEvent(
    id: 'e',
    title: s['title'] as String,
    start: start,
    end: end,
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: s['theme'] == 'dark' ? VivordoTheme.dark : VivordoTheme.light,
      home: Builder(
        builder: (context) => Scaffold(
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => showCalendarEventSummarySheet(
              context,
              event: CalendarEventSummaryData(
                title: event.title,
                start: start,
                end: end,
                isAllDay: false,
                isRecurring: s['repeats'] == true,
                color: const Color(0xFF5B7BE8),
                calendarName: s['calendar'] as String? ?? 'Google Calendar',
                canEdit: true,
                typeEvent: event,
                reaction: s['usual'] == null
                    ? null
                    : _reaction(s, start, minutes),
              ),
              // This harness is test code that lives outside test/.
              // ignore: invalid_use_of_visible_for_testing_member
              sources: EventSummarySources(
                score: (_) async => CognitiveLoadScore(
                  eventId: 'e',
                  score: s['load'] as int? ?? 40,
                  category: s['category'] as String? ?? 'collaboration',
                  reason: '',
                  usedAi: false,
                  confidence: 1,
                ),
                reaction: (_, _) async => null,
                patterns: () async => MeetingPatterns.empty,
                heartFactor: (_, _) async => switch (s['heart']) {
                  final Map h => (
                    start: start,
                    end: end,
                    factor: (h['factor'] as num?)?.toDouble(),
                    reason: h['reason'] as String,
                    above: h['above'] as int? ?? 0,
                    readings: h['readings'] as int? ?? minutes,
                    minutes: minutes,
                  ),
                  _ => null,
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle();
  final scroll = (s['scroll'] as num?)?.toDouble() ?? 0;
  if (scroll > 0) {
    await tester.drag(find.byType(Scrollable).last, Offset(0, -scroll));
    await tester.pumpAndSettle();
  }
}

ThemeData _theme(Spec s) =>
    s['theme'] == 'dark' ? VivordoTheme.dark : VivordoTheme.light;

Future<void> _scroll(WidgetTester tester, Spec s) async {
  final scroll = (s['scroll'] as num?)?.toDouble() ?? 0;
  if (scroll <= 0) return;
  await tester.drag(find.byType(Scrollable).last, Offset(0, -scroll));
  await tester.pumpAndSettle();
}

/// The Calendar screen on one day (My Day, calendar icon, tap a day).
/// Events: title, start "HH:mm", minutes. Priorities aren't supported yet:
/// DailyPriority needs a Firestore reference.
Future<void> _calendarDay(WidgetTester tester, Spec s) async {
  final day = DateTime.parse(s['day'] as String);
  final events = [
    for (final (i, Spec e) in (s['events'] as List).cast<Spec>().indexed)
      () {
        final clock = (e['start'] as String).split(':').map(int.parse).toList();
        final start = DateTime(
          day.year,
          day.month,
          day.day,
          clock[0],
          clock[1],
        );
        return gcal.Event(
          id: 'e$i',
          summary: e['title'] as String,
          start: gcal.EventDateTime(dateTime: start.toUtc()),
          end: gcal.EventDateTime(
            dateTime: start.add(Duration(minutes: e['minutes'] as int)).toUtc(),
          ),
        );
      }(),
  ];
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: _theme(s),
      home: MonthCalendarScreen(
        initialDay: day,
        // ignore: invalid_use_of_visible_for_testing_member
        sources: MonthCalendarSources(
          events: (_, _) async => events,
          priorities: (_) => Stream.value(const []),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _scroll(tester, s);
}

/// My Day's daily brief card during the day: Capacity left, free by
/// tonight, booked and spent. morning = Capacity at the start of the day,
/// spent = Effort so far, booked = Demand still ahead; "now" ("HH:mm")
/// places the sun. The headline and summary are the app's own for those
/// numbers unless given; events and priorities are the counts still ahead.
/// fix {title, saves} shows "Move ... to a lighter day" under the summary.
Future<void> _dailyBrief(WidgetTester tester, Spec s) async {
  final clock = (s['now'] as String? ?? '13:00').split(':').map(int.parse);
  final theme = _theme(s);
  final live = capacityLeft(
    morning: s['morning'] as int,
    effortSoFar: (s['spent'] as num).toDouble(),
    demand: (s['booked'] as num).toDouble(),
  );
  final fix = s['fix'] as Spec?;
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Scaffold(
        body: SafeArea(
          // Scrolls on My Day, so the card is as tall as its content.
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: DailyBriefCard(
              // ponytail: My Day's headline switch (my_day_screen.dart),
              // copied for the daytime case; share it if this drifts.
              headline:
                  s['headline'] as String? ??
                  switch (live.fit) {
                    DemandFit.roomToSpare => roomToSpareHeadline(),
                    DemandFit.over => 'More than you’ve got left',
                    DemandFit.full => 'A full day ahead',
                  },
              summary:
                  s['summary'] as String? ??
                  remainingToday(
                    s['events'] as int? ?? 0,
                    s['priorities'] as int? ?? 0,
                  ),
              action: fix == null
                  ? null
                  : BriefFix(
                      fixes: [
                        DayFix(
                          kind: DayFixKind.movePriority,
                          id: 'p',
                          title: fix['title'] as String,
                          demandSaved: (fix['saves'] as num).toDouble(),
                        ),
                      ],
                      onOpen: (_) {},
                      onHide: () {},
                    ),
              capacityScore: s['morning'] as int,
              capacityLabel: s['label'] as String? ?? 'Near your usual',
              scheduleScore: (s['booked'] as num).round(),
              scheduleLabel: 'Remaining today',
              footer: s['footer'] as String? ?? '',
              now: DateTime(2026, 1, 1, clock.first, clock.last),
              capacityLeft: live,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

const _screens = {
  'event_sheet': _eventSheet,
  'calendar_day': _calendarDay,
  'daily_brief': _dailyBrief,
};

void main() {
  final specPath = Platform.environment['SCREENS_SPEC'];
  if (specPath == null) {
    test('needs SCREENS_SPEC', () => fail('run tool/screens/render.sh'));
    return;
  }
  final spec = jsonDecode(File(specPath).readAsStringSync()) as Spec;
  final out = Directory(
    Platform.environment['SCREENS_OUT'] ?? '${File(specPath).parent.path}/out',
  )..createSync(recursive: true);
  final device = spec['device'] as Spec? ?? const {};
  // iPhone 18 Pro: 402 x 874 points at 3x, with its safe areas.
  final width = (device['width'] as num? ?? 402).toDouble();
  final height = (device['height'] as num? ?? 874).toDouble();
  final ratio = (device['ratio'] as num? ?? 3).toDouble();

  setUpAll(_loadFonts);

  for (final Spec screen in (spec['screens'] as List).cast<Spec>()) {
    testWidgets(screen['name'] as String, (tester) async {
      tester.view.physicalSize = Size(width * ratio, height * ratio);
      tester.view.devicePixelRatio = ratio;
      tester.view.padding = FakeViewPadding(
        top: 62 * ratio,
        bottom: 34 * ratio,
      );
      debugDisableShadows = false;
      addTearDown(tester.view.reset);
      try {
        await _screens[screen['screen']]!(tester, {
          'theme': spec['theme'],
          ...screen,
        });
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile(
            Uri.file('${out.absolute.path}/${screen['name']}.png'),
          ),
        );
      } finally {
        debugDisableShadows = true;
      }
    });
  }
}
