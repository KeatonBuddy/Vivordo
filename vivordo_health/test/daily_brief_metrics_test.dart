import 'package:flutter_test/flutter_test.dart';
import 'package:vivordo_health/src/utils/daily_brief_metrics.dart';
import 'package:vivordo_health/src/utils/home_metrics_summary.dart';

void main() {
  final now = DateTime(2026, 9, 22, 14);
  MetricDayEntry day(int number, {double sleep = 8}) => MetricDayEntry(
    dayKey: '2026-09-${number.toString().padLeft(2, '0')}',
    data: {
      'sleep': {'avg': sleep},
    },
  );

  test('today\'s sleep and the nights before it', () {
    final metrics = DailyBriefMetrics([
      for (var n = 15; n <= 22; n++) day(n),
    ], isFromCache: true);
    final result = metrics.summarize(now);
    expect(result.sleep, 8);
    expect(result.priorNights, 7);
    expect(result.isFromCache, true);
  });

  test('reuses the same-minute summary', () {
    final metrics = DailyBriefMetrics([day(22)]);
    final first = metrics.summarize(now);
    expect(
      identical(first, metrics.summarize(now.add(const Duration(seconds: 30)))),
      true,
    );
    expect(
      identical(first, metrics.summarize(now.add(const Duration(hours: 2)))),
      false,
    );
  });

  test('missing data and day rollover never reuse yesterday as current', () {
    expect(DailyBriefMetrics([]).summarize(now).sleep, isNull);
    final metrics = DailyBriefMetrics([day(22)]);
    metrics.summarize(now);
    expect(metrics.summarize(DateTime(2026, 9, 23)).sleep, isNull);
  });
}
