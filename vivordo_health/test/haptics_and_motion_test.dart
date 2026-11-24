import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';
import 'package:vivordo_health/widgets/numeric_text.dart';

void main() {
  /// The haptics asked of the platform while [body] runs.
  Future<List<String?>> haptics(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    final felt = <String?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          felt.add(call.arguments as String?);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await body();
    return felt;
  }

  testWidgets('a toast is felt by its outcome; a plain one is silent', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final felt = await haptics(tester, () async {
      showToast(context, 'Saved', kind: ToastKind.success);
      showToast(context, 'Couldn’t save', kind: ToastKind.error);
      showToast(context, 'Moved to tomorrow');
    });
    expect(felt, [
      'HapticFeedbackType.successNotification',
      'HapticFeedbackType.errorNotification',
    ]);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('a segment ticks when the choice changes', (tester) async {
    var picked = 'kg';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => AppSegmented<String>(
              segments: const {'kg': 'kg', 'lbs': 'lbs'},
              value: picked,
              onChanged: (v) => setState(() => picked = v),
            ),
          ),
        ),
      ),
    );
    final felt = await haptics(tester, () async {
      await tester.tap(find.text('lbs'));
      await tester.pumpAndSettle();
    });
    expect(picked, 'lbs');
    expect(felt, ['HapticFeedbackType.selectionClick']);
  });

  testWidgets('a pull-to-refresh taps, then refreshes', (tester) async {
    var refreshed = 0;
    final felt = await haptics(
      tester,
      () => hapticRefresh(() async => refreshed++)(),
    );
    expect(refreshed, 1);
    expect(felt, ['HapticFeedbackType.mediumImpact']);
  });

  testWidgets('a number rolls to its new value, but not on first show', (
    tester,
  ) async {
    Widget number(String value, {bool still = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: Center(child: NumericText(value)),
      ),
    );
    await tester.pumpWidget(number('1,204'));
    expect(find.text('1,204'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);

    await tester.pumpWidget(number('1,310'));
    await tester.pump(const Duration(milliseconds: 100));
    // Both for a moment: one leaving, one arriving.
    expect(find.text('1,204'), findsOneWidget);
    expect(find.text('1,310'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('1,204'), findsNothing);

    // Reduce Motion, from a fresh start: a straight swap.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(number('1,310', still: true));
    await tester.pumpWidget(number('1,400', still: true));
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.text('1,310'), findsNothing);
    expect(find.text('1,400'), findsOneWidget);
  });
}
