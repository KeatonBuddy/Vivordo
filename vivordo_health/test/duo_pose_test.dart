import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foldable/foldable.dart';
import 'package:vivordo_health/widgets/duo_layout.dart';

void main() {
  test('iPhone Duo poses from the window size', () {
    expect(DuoPose.fromSize(const Size(402, 874)), DuoPose.none); // 18 Pro
    expect(DuoPose.fromSize(const Size(393, 852)), DuoPose.none);
    expect(DuoPose.fromSize(const Size(466, 678)), DuoPose.closed);
    // The iOS 27.2 simulator's inner display is 951×669 pt.
    expect(DuoPose.fromSize(const Size(951, 669)), DuoPose.openLandscape);
    expect(DuoPose.fromSize(const Size(669, 951)), DuoPose.openPortrait);
    expect(DuoPose.fromSize(const Size(890, 626)), DuoPose.openLandscape);
  });

  testWidgets('DuoPanes puts the gutter on the hinge', (tester) async {
    tester.view.physicalSize = const Size(890, 626);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Padding(
          padding: EdgeInsets.only(left: 20, right: 111),
          child: DuoPanes(
            leftInset: 20,
            extra: SizedBox(key: Key('left'), height: 10),
            cover: SizedBox(key: Key('right'), height: 10),
          ),
        ),
      ),
    );
    // Left pane ends 16 before the hinge at 445, right starts 16 after.
    expect(tester.getRect(find.byKey(const Key('left'))).right, 445 - 16);
    expect(tester.getRect(find.byKey(const Key('right'))).left, 445 + 16);
  });

  test('tab bar edge and pane count per pose', () {
    expect(DuoPose.none.trailingTabBar, isFalse);
    expect(DuoPose.closed.trailingTabBar, isTrue);
    expect(DuoPose.openLandscape.trailingTabBar, isTrue);
    expect(DuoPose.openPortrait.trailingTabBar, isFalse);
    expect(DuoPose.openLandscape.twoPane, isTrue);
    expect(DuoPose.closed.twoPane, isFalse);
  });

  testWidgets('only a phone with a hinge gets the Duo layouts', (tester) async {
    // An iPad mini's window is Duo-shaped: 744×1133.
    tester.view.physicalSize = const Size(744, 1133);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<DuoPose> poseWith(FoldableSupportLevel? level) async {
      late DuoPose pose;
      final probe = Builder(
        builder: (context) {
          pose = DuoPose.of(context);
          return const SizedBox();
        },
      );
      await tester.pumpWidget(
        level == null
            ? probe
            : DuoMediaQuery(
                data: FoldableData.unsupported.copyWith(
                  capabilities: FoldableCapabilities(
                    supportLevel: level,
                    isFoldable: level == FoldableSupportLevel.available,
                    hingeApiPresent: true,
                    regionApiPresent: true,
                    angleUnitVerified: true,
                    strategy: 'test',
                  ),
                ),
                child: probe,
              ),
      );
      return pose;
    }

    expect(
      await poseWith(FoldableSupportLevel.available),
      DuoPose.openPortrait,
    );
    // The Duo just after launch, before the hinge's first reading.
    expect(await poseWith(FoldableSupportLevel.unknown), DuoPose.openPortrait);
    expect(await poseWith(FoldableSupportLevel.availableNoHinge), DuoPose.none);
    expect(await poseWith(FoldableSupportLevel.unsupported), DuoPose.none);
    expect(await poseWith(null), DuoPose.none);
  });
}
