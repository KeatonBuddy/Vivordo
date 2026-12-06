import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/screens/hrv_detail_screen.dart';
import 'package:vivordo_health/screens/vo2_max_detail_screen.dart';
import 'package:vivordo_health/src/services/achievement_inputs.dart';
import 'package:vivordo_health/src/utils/hrv.dart';

AchievementMetricDay day(Map<String, Object?> fields) =>
    projectAchievementDay((path) => fields[path]);

// Same cases as functions/test/hrv.test.js, so app and server agree.
void main() {
  Map<String, dynamic> apple(double avg) => {
    'hrv': {'avg': avg, 'source': 'apple_health'},
  };
  Map<String, dynamic> whoop(double avg) => {
    'hrv_rmssd': {'avg': avg, 'source': 'whoop', 'method': 'rmssd'},
  };

  test('readings are keyed by kind and ignore unknown or invalid values', () {
    expect(hrvReadings({...apple(61), ...whoop(44)}), {
      'rmssd:whoop': 44,
      'sdnn': 61,
    });
    expect(
      hrvReadings({
        'hrv_rmssd': {'avg': 40, 'source': 'garmin'},
        'hrv': {'avg': 0},
      }),
      isEmpty,
    );
    expect(hrvReadings(null), isEmpty);
  });

  test(
    'usual needs 7 readings in the 90 days before, then takes the median',
    () {
      final today = DateTime(2026, 12, 4);
      final days = {
        for (var i = 1; i <= 6; i++)
          today.subtract(Duration(days: i)): 40.0 + i,
        today: 99.0, // the day itself never counts
        today.subtract(const Duration(days: 91)): 10.0, // too old
      };
      expect(hrvNormal(days, today), isNull);
      days[today.subtract(const Duration(days: 7))] = 47;
      expect(hrvNormal(days, today), 44);
    },
  );

  test('within 5% of the usual is about it', () {
    expect(hrvVersus(52.6, 50), 'above');
    expect(hrvVersus(52.5, 50), 'about');
    expect(hrvVersus(47.5, 50), 'about');
    expect(hrvVersus(47.4, 50), 'below');
  });

  test("history keeps the wearable's kind and never mixes in Apple's", () {
    final history = hrvHistory({
      '2026-12-01': day({'hrv.avg': 30}),
      '2026-12-02': day({
        'hrv.avg': 31,
        'hrv_rmssd.avg': 55,
        'hrv_rmssd.source': 'whoop',
      }),
      'bad-key': day({'hrv_rmssd.avg': 60, 'hrv_rmssd.source': 'whoop'}),
    })!;
    expect(history.kind, 'rmssd:whoop');
    expect(history.days, {DateTime(2026, 12, 2): 55.0});
    expect(hrvHistory({'2026-12-01': day({})}), isNull);
  });

  test('VO2 max levels match Physical Health', () {
    expect(vo2Level(48, 40), 'Excellent');
    expect(vo2Level(42, 40), 'Above average');
    expect(vo2Level(38, 40), 'Average');
    expect(vo2Level(37.9, 40), 'Below average');
  });
}
