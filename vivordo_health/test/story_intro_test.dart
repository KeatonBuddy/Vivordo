import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/screens/story_intro_screen.dart';

/// With Reduce Motion, so every step lands at once and nothing loops.
Future<void> _open(
  WidgetTester tester,
  VoidCallback onDone, {
  int? capacity,
  bool live = false,
}) async {
  tester.view.physicalSize = const Size(402 * 3, 874 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: live
              ? StoryIntroScreen(
                  onDone: onDone,
                  connectHealth: () async => true,
                  todayCapacity: () async => capacity,
                  connectCalendar: () async => true,
                  endsAtPaywall: true,
                )
              : StoryIntroScreen(onDone: onDone),
        ),
      ),
    ),
  );
}

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  await tester.pumpAndSettle();
}

Future<void> _toMyCapacity(WidgetTester tester) async {
  for (final signal in ['Sleep', 'HRV', 'Resting heart rate']) {
    await _tap(tester, signal);
  }
  expect(find.text('82'), findsOneWidget);
  expect(find.text('Sample'), findsOneWidget);
  await _tap(tester, 'Connect Apple Health');
  await _tap(tester, 'Allow');
  expect(find.text('86'), findsOneWidget);
  expect(find.text('Your data'), findsOneWidget);
}

void main() {
  testWidgets('skipping the calendar still plays a sample day to the end', (
    tester,
  ) async {
    var done = false;
    await _open(tester, () => done = true);
    await _toMyCapacity(tester);

    await _tap(tester, 'Skip for now');
    expect(find.text('Sample day'), findsOneWidget);
    expect(
      find.text('Your energy today, from last night’s sleep'),
      findsOneWidget,
    );
    expect(find.text('30'), findsOneWidget);
    expect(find.text('Low'), findsOneWidget);
    expect(find.text('Burnout check · worth watching'), findsOneWidget);
    expect(find.text('Continue'), findsNothing);

    // Only the report moves, and it gives the day back.
    await _tap(tester, 'Client pitch');
    expect(find.text('30'), findsOneWidget);
    await _tap(tester, 'Write quarterly report');
    expect(find.text('54'), findsOneWidget);
    expect(find.text('Burnout check · steady'), findsOneWidget);

    await _tap(tester, 'Continue');
    expect(find.text('Your day spends it'), findsOneWidget);
    await _tap(tester, 'Start my free month');
    expect(find.text('You’re all set'), findsOneWidget);
    await _tap(tester, 'Open my day');
    expect(done, isTrue);
  });

  testWidgets('with the calendar, dragging the report to tomorrow fixes it', (
    tester,
  ) async {
    await _open(tester, () {});
    await _toMyCapacity(tester);
    await _tap(tester, 'Add my calendar');
    await _tap(tester, 'Allow');
    expect(find.text('Sample day'), findsNothing);
    expect(find.text('30'), findsOneWidget);

    final from = tester.getCenter(find.text('Write quarterly report'));
    final to = tester.getCenter(find.text('Drop the report here'));
    final drag = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 50));
    await drag.moveTo(Offset.lerp(from, to, .5)!);
    await tester.pump(const Duration(milliseconds: 50));
    await drag.moveTo(to);
    await tester.pump(const Duration(milliseconds: 50));
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text('54'), findsOneWidget);
  });

  testWidgets('as onboarding: real Capacity, sample day, on to the paywall', (
    tester,
  ) async {
    var done = 0;
    await _open(tester, () => done++, capacity: 72, live: true);
    for (final signal in ['Sleep', 'HRV', 'Resting heart rate']) {
      await _tap(tester, signal);
    }
    await _tap(tester, 'Connect Apple Health');
    expect(find.text('72. That’s yours today.'), findsOneWidget);
    expect(find.text('Your data'), findsOneWidget);
    // No sample reading is passed off as theirs.
    expect(find.text('7h 40m'), findsNothing);

    await _tap(tester, 'Add my calendar');
    expect(find.text('Sample day'), findsOneWidget);
    expect(find.text('30'), findsOneWidget);
    await _tap(tester, 'Write quarterly report');
    await _tap(tester, 'Continue');
    expect(find.textContaining('CA\$'), findsNothing);
    await _tap(tester, 'Start my free month');
    expect(done, 1);
  });

  testWidgets('as onboarding: no Capacity in time keeps the sample', (
    tester,
  ) async {
    await _open(tester, () {}, live: true);
    for (final signal in ['Sleep', 'HRV', 'Resting heart rate']) {
      await _tap(tester, signal);
    }
    await _tap(tester, 'Connect Apple Health');
    expect(find.text('Here’s a sample for now.'), findsOneWidget);
    expect(find.text('Sample'), findsOneWidget);
    expect(find.text('86'), findsOneWidget);
  });
}
