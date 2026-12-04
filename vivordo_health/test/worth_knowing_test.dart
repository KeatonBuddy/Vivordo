import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/utils/worth_knowing.dart';

void main() {
  WorthKnowing? rank({
    String? burnout,
    bool pattern = false,
    bool mood = true,
    bool evening = false,
  }) => rankWorthKnowing(
    burnoutLevel: burnout,
    patternToday: pattern,
    moodLogged: mood,
    evening: evening,
  );

  test('the first state that applies wins', () {
    expect(
      rank(burnout: 'warning', pattern: true, mood: false, evening: true),
      WorthKnowing.burnout,
    );
    expect(rank(burnout: 'watch'), WorthKnowing.burnout);
    expect(
      rank(burnout: 'steady', pattern: true, mood: false),
      WorthKnowing.pattern,
    );
    expect(rank(mood: false, evening: true), WorthKnowing.mood);
    expect(rank(evening: true), WorthKnowing.evening);
  });

  test('nothing stands out on a steady, logged day', () {
    expect(rank(burnout: 'learning'), isNull);
    expect(rank(), isNull);
  });
}
