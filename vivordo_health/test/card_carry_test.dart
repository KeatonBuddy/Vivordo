import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/widgets/card_carry.dart';

void main() {
  testWidgets('the number travels to the screen, which is drawn late, and '
      'comes back', (tester) async {
    final from = CarryKeys();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Align(
            alignment: Alignment.bottomRight,
            child: GestureDetector(
              onTap: () => pushCardCarry(
                context,
                from: from,
                number: '9,410',
                page: const Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: CarryTarget(
                      CarryPart.card,
                      child: CarryTarget(
                        CarryPart.number,
                        child: Text('9,410', style: TextStyle(fontSize: 40)),
                      ),
                    ),
                  ),
                ),
              ),
              child: KeyedSubtree(
                key: from.card,
                child: Text('9,410', key: from.number),
              ),
            ),
          ),
        ),
      ),
    );
    final home = tester.getTopLeft(find.byKey(from.number));

    await tester.tap(find.byKey(from.card));
    await tester.pump();
    // The copy sets off once the screen's card has been laid out.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));
    // Halfway: the tile's, the travelling copy and the screen's own.
    expect(find.text('9,410'), findsNWidgets(3));
    final flying = tester.getTopLeft(find.text('9,410').last);
    expect(flying.dx, lessThan(home.dx));
    expect(flying.dy, lessThan(home.dy));
    // The screen's card is still hidden while the copy is on its way.
    final card = tester.widget<FadeTransition>(
      find
          .ancestor(
            of: find.text('9,410').at(1),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(card.opacity.value, 0);

    await tester.pumpAndSettle();
    expect(find.text('9,410'), findsOneWidget);
    expect(tester.getTopLeft(find.text('9,410')), Offset.zero);

    Navigator.of(tester.element(find.text('9,410'))).pop();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('9,410')), home);
  });

  testWidgets('a screen still reading its data: the card waits for it, and '
      'the next time sets off at once', (tester) async {
    final from = CarryKeys();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Align(
            alignment: Alignment.bottomRight,
            child: GestureDetector(
              onTap: () => pushCardCarry(
                context,
                from: from,
                number: '58',
                page: const _LateScreen(),
              ),
              child: KeyedSubtree(
                key: from.card,
                child: Text('58', key: from.number),
              ),
            ),
          ),
        ),
      ),
    );
    final home = tester.getTopLeft(find.byKey(from.number));
    Offset copy() => tester.getTopLeft(find.text('58').last);

    await tester.tap(find.byKey(from.card));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    // The route is over, the screen has nothing yet: the copy is at home.
    expect(find.text('58'), findsOneWidget);
    expect(copy(), home);

    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));
    expect(copy().dy, lessThan(home.dy));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('58')), Offset.zero);

    Navigator.of(tester.element(find.text('58'))).pop();
    await tester.pumpAndSettle();

    // Again: it knows where the card landed, so it does not wait.
    await tester.tap(find.byKey(from.card));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));
    expect(find.text('58'), findsNWidgets(2));
    expect(copy().dy, lessThan(home.dy));
    // It waits just short of landing until the screen's card is there.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('58')), Offset.zero);
  });
}

/// Draws its card a second after opening, like a screen reading its data.
class _LateScreen extends StatefulWidget {
  const _LateScreen();

  @override
  State<_LateScreen> createState() => _LateScreenState();
}

class _LateScreenState extends State<_LateScreen> {
  late final _data = Future<void>.delayed(const Duration(seconds: 1));

  @override
  Widget build(BuildContext context) => Scaffold(
    body: FutureBuilder<void>(
      future: _data,
      builder: (context, data) => data.connectionState != ConnectionState.done
          ? const SizedBox.shrink()
          : const Align(
              alignment: Alignment.topLeft,
              child: CarryTarget(
                CarryPart.card,
                child: CarryTarget(
                  CarryPart.number,
                  child: Text('58', style: TextStyle(fontSize: 40)),
                ),
              ),
            ),
    ),
  );
}
