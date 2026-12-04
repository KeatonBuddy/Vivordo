import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/services/circle_profile_service.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/widgets/home_circle_preview.dart';

void main() {
  Widget preview(List<CircleProfile> friends, {VoidCallback? onOpen}) =>
      MaterialApp(
        theme: VivordoTheme.light,
        home: Scaffold(
          body: HomeCirclePreview(
            friends: friends,
            onOpenCircle: onOpen ?? () {},
            invites: Stream.value(const []),
            activities: Stream.value(const []),
            engagement: Stream.value(
              const CircleDailyEngagement(likes: 2, comments: 1),
            ),
            uid: 'me',
          ),
        ),
      );

  CircleProfile friend(String name) =>
      CircleProfile(uid: name, username: name, friendCode: '', bio: '');

  testWidgets('header shows friends and today\'s likes, and opens Circle', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      preview([friend('Sam'), friend('Kai')], onOpen: () => opened++),
    );
    await tester.pump();
    expect(find.text('1 update today'), findsOneWidget);
    expect(find.text('2 new'), findsOneWidget);
    await tester.tap(find.text('1 update today'));
    expect(opened, 1);
  });

  testWidgets('no header before you have friends', (tester) async {
    await tester.pumpWidget(preview(const []));
    await tester.pump();
    expect(find.textContaining('today'), findsNothing);
    expect(find.text('Invite a friend'), findsOneWidget);
  });
}
