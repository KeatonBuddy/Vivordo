import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/utils/desk_glance.dart';
import 'package:vivordo_health/widgets/desk_mode.dart';

void main() {
  testWidgets('desk mode leads with Capacity left, never Stress', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 2000);
    addTearDown(tester.view.reset);
    DeskGlance.stress.value = 61;
    DeskGlance.capacity.value = 76;
    DeskGlance.capacityLeft.value = 68;
    await tester.pumpWidget(const MaterialApp(home: DeskMode()));
    expect(find.text('68 left'), findsOneWidget);
    expect(find.text('Started at 76'), findsOneWidget);
    expect(find.textContaining('Stress'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
