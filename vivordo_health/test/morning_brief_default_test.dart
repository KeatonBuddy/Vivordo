import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/services/morning_brief.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the brief turns on at 7 AM unless the user already chose', () async {
    final db = FakeFirebaseFirestore();
    final fresh = db.doc('users/fresh');
    await fresh.set({
      'preferences': {'notificationsEnabled': true},
    });
    await MorningBrief.enableByDefault(fresh);
    final prefs = (await fresh.get()).data()!['preferences'] as Map;
    expect(prefs['notificationsEnabled'], true);
    expect(prefs['morningBrief'], containsPair('enabled', true));
    expect(prefs['morningBrief'], containsPair('minutes', 7 * 60));

    // Switched off in Settings stays off.
    final off = db.doc('users/off');
    await off.set({
      'preferences': {
        'morningBrief': {'enabled': false, 'minutes': 480},
      },
    });
    await MorningBrief.enableByDefault(off);
    expect(((await off.get()).data()!['preferences'] as Map)['morningBrief'], {
      'enabled': false,
      'minutes': 480,
    });
  });
}
