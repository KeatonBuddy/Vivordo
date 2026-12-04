import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/utils/day_effort.dart';
import 'package:vivordo_health/src/utils/server_capacity.dart';
import 'package:vivordo_health/widgets/home_capacity_card.dart';

void main() {
  test('started line compares the morning with your usual', () {
    expect(capacityStartedLine(82, null), 'Started at 82');
    expect(capacityStartedLine(82, 81), 'Started at 82, about your usual');
    expect(capacityStartedLine(82, 76), 'Started at 82, 6 above your usual');
    expect(capacityStartedLine(60, 70.4), 'Started at 60, 10 below your usual');
  });

  test('mornings are the last seven days with a Capacity, oldest first', () {
    final days = {
      for (var d = 1; d <= 9; d++)
        '2026-12-0$d': <String, dynamic>{
          if (d != 5) 'capacity': {'score': 70 + d},
        },
    };
    final mornings = capacityMornings(days, '2026-12-08');
    expect(mornings.map((m) => m.score), [71, 72, 73, 74, 76, 77, 78]);
    expect(mornings.last.day, DateTime(2026, 12, 8));
  });

  testWidgets('shows what is left and opens the rest of the day', (
    tester,
  ) async {
    final now = DateTime(2026, 12, 4, 14);
    final live = capacityLeft(morning: 82, effortSoFar: 6, demand: 18);
    var steps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HomeCapacityCard(
              capacity: const ServerCapacity(
                score: 82,
                label: 'high',
                provisional: false,
                note: '',
                usual: 76,
                inputs: ['Sleep 7h 4m', 'HRV above usual'],
              ),
              live: live,
              path: [
                (at: now, left: 76),
                (at: now.add(const Duration(hours: 2)), left: 58),
              ],
              mornings: [
                (day: DateTime(2026, 12, 3), score: 70),
                (day: DateTime(2026, 12, 4), score: 82),
              ],
              loading: false,
              onInfoTap: () {},
              vitals: [
                (
                  icon: CupertinoIcons.moon_fill,
                  color: Colors.white,
                  value: '3,796',
                  label: 'Steps',
                  onTap: () => steps++,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('76'), findsOneWidget);
    expect(find.text('Plenty left'), findsOneWidget);
    expect(find.text('Started at 82, 6 above your usual'), findsOneWidget);
    // Sleep is in the row below, not repeated as a chip.
    expect(find.text('Sleep 7h 4m'), findsNothing);
    expect(find.text('HRV above usual'), findsOneWidget);
    expect(find.text('Your last mornings'), findsNothing);

    await tester.tap(find.text('3,796'));
    expect(steps, 1);

    await tester.tap(find.bySemanticsLabel('Show the rest of today'));
    await tester.pumpAndSettle();
    expect(find.text('18 booked · 58 free by tonight'), findsOneWidget);
    expect(find.text('Your last mornings'), findsOneWidget);
  });
}
