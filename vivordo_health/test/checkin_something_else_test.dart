import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/services/panda_prompts.dart';

void main() {
  test('only the "none of these" chips open a typed answer', () {
    for (final chip in [
      'Something else',
      'Something else 🙋',
      'Other',
      'Other…',
    ]) {
      expect(PandaPrompts.isSomethingElse(chip), isTrue, reason: chip);
    }
    for (final chip in [
      'Work or study',
      'Brother visiting',
      'Another deadline',
    ]) {
      expect(PandaPrompts.isSomethingElse(chip), isFalse, reason: chip);
    }
  });
}
