import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/utils/server_capacity.dart';
import 'package:vivordo_health/widgets/first_capacity.dart';

void main() {
  FirstCapacityState state({
    bool hasScore = false,
    bool importing = false,
    bool answered = false,
    bool checkInOpen = true,
  }) => firstCapacityState(
    hasScore: hasScore,
    importing: importing,
    answered: answered,
    checkInOpen: checkInOpen,
  );

  test('a score always shows; without one it waits, asks, or says later', () {
    expect(state(hasScore: true, importing: true), FirstCapacityState.score);
    expect(state(importing: true), FirstCapacityState.working);
    expect(state(answered: true), FirstCapacityState.working);
    expect(state(), FirstCapacityState.ask);
    expect(state(checkInOpen: false), FirstCapacityState.later);
  });

  const capacity = ServerCapacity(
    score: 74,
    label: 'moderate',
    provisional: false,
    note: 'Still learning your usual',
  );

  testWidgets('counts up to the score and names the level', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: FirstCapacityCard(capacity: capacity)),
      ),
    );
    expect(find.text('74'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('74'), findsOneWidget);
    expect(find.text('Moderate'), findsOneWidget);
    expect(find.text('Still learning your usual'), findsOneWidget);
  });

  testWidgets('words mode shows the level, never the number', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FirstCapacityCard(capacity: capacity, showNumbers: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('74'), findsNothing);
    expect(find.text('Moderate'), findsOneWidget);
  });
}
