import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/screens/capacity_screen.dart';
import 'package:vivordo_health/src/utils/day_effort.dart';
import 'package:vivordo_health/src/utils/score_breakdown.dart';
import 'package:vivordo_health/src/utils/server_capacity.dart';

void main() {
  const capacity = ServerCapacity(
    score: 76,
    label: 'moderate',
    provisional: false,
    note: 'Near your usual',
    usual: 84,
    breakdown: [BreakdownRow('Overnight body', 'HRV below', points: -5)],
  );
  final now = DateTime(2026, 12, 4, 14);

  Widget screen({bool numbers = true, bool evening = false}) => CapacityScreen(
    capacity: capacity,
    live: capacityLeft(morning: 76, effortSoFar: 15, demand: 9),
    path: [(at: now, left: 61)],
    evening: evening,
    spent: const [BreakdownRow('Design review', '10:00 AM', points: 15)],
    ahead: const [BreakdownRow('Evening walk', '6:00 PM', points: 9)],
    showNumbers: numbers,
    onInfoTap: () {},
  );

  testWidgets('shows what is left, what took it and what is still booked', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(home: screen()));
    await tester.pumpAndSettle();
    expect(find.text('61'), findsOneWidget);
    expect(find.text('About 52 free by tonight · 9 still booked'), findsOne);
    expect(find.text('Started at 76, 8 below your usual'), findsOneWidget);
    expect(find.text('Design review'), findsOneWidget);
    expect(find.text('Evening walk'), findsNothing);

    await tester.ensureVisible(find.text('Still to come · 9'));
    await tester.tap(find.text('Still to come · 9'));
    await tester.pumpAndSettle();
    expect(find.text('Evening walk'), findsOneWidget);
    expect(find.text('Design review'), findsNothing);
    expect(find.text('Why 76 this morning'), findsOneWidget);
    expect(find.text('−5'), findsOneWidget);
  });

  testWidgets('opens before today has a score', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CapacityScreen(capacity: null, live: null, onInfoTap: () {}),
      ),
    );
    expect(find.text('No Capacity yet'), findsOneWidget);
    expect(find.text('How Capacity works'), findsOneWidget);
    expect(find.text('Through today'), findsNothing);
  });

  testWidgets('details wait until Home has faded out behind the tile', (
    tester,
  ) async {
    double shown() => tester
        .widget<Opacity>(
          find
              .ancestor(
                of: find.text('Through today'),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              PageRouteBuilder<void>(
                transitionDuration: const Duration(milliseconds: 600),
                pageBuilder: (_, _, _) => screen(),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(shown(), 0);
    // One frame starts the draw-in, the next shows it under way.
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 100));
    expect(shown(), greaterThan(0));
    await tester.pumpAndSettle();
    expect(shown(), 1);

    // Going back draws them out before the screen leaves.
    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(shown(), lessThan(.5));
    expect(find.text('open'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Through today'), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('words mode shows states, not scores', (tester) async {
    await tester.pumpWidget(MaterialApp(home: screen(numbers: false)));
    await tester.pumpAndSettle();
    expect(find.text('61'), findsNothing);
    expect(find.text('Spent'), findsOneWidget);
    expect(find.text('All of it'), findsOneWidget);
    expect(find.text('Held it back'), findsOneWidget);
  });
}
