import 'package:intl/intl.dart';

import 'energy_forecast.dart';
import 'home_metrics_summary.dart';
import 'sleep_nights.dart';
import 'performance_trace.dart';

/// A decoded snapshot retained between clock ticks. Firestore documents are
/// decoded once on arrival, never from a widget builder.
class DailyBriefMetrics {
  DailyBriefMetrics(this.documents, {this.isFromCache = false});
  final List<MetricDayEntry> documents;
  final bool isFromCache;
  DateTime? _minute;
  DailyBriefMetricsSummary? _summary;

  DailyBriefMetricsSummary summarize(DateTime now) => PerformanceTrace.measure(
    'metrics.summary.dailyBrief',
    () => _summarize(now),
  );

  DailyBriefMetricsSummary _summarize(DateTime now) {
    final minute = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    if (_minute == minute && _summary != null) return _summary!;
    final todayKey = DateFormat('yyyy-MM-dd').format(now);
    final todayDocuments = documents.where((d) => d.dayKey == todayKey);
    final data = todayDocuments.isEmpty ? null : todayDocuments.first.data;
    final previous = documents.where((d) => d.dayKey.compareTo(todayKey) < 0);
    final sleep = ((data?['sleep'] as Map?)?['avg'] as num?)?.toDouble();
    final sleepInBed = (data?['sleep'] as Map?)?['measure'] == 'inBed';
    final latestHeartRate = data == null
        ? null
        : summarizeHomeMetrics(
            days: [MetricDayEntry(dayKey: todayKey, data: data)],
            now: now,
          ).latestHeartRate;

    _minute = minute;
    return _summary = DailyBriefMetricsSummary(
      sleep: sleep,
      sleepInBed: sleepInBed,
      healthTime: latestHeartRate?.timestamp,
      isFromCache: isFromCache,
      priorNights: previous
          .where((d) => ((d.data['sleep'] as Map?)?['avg'] as num? ?? 0) > 0)
          .length,
      sleepNights: sleepNights(documents.map((d) => d.data)),
    );
  }
}

class DailyBriefMetricsSummary {
  const DailyBriefMetricsSummary({
    required this.sleep,
    this.sleepInBed = false,
    required this.healthTime,
    required this.isFromCache,
    required this.priorNights,
    this.sleepNights = const [],
  });
  final double? sleep;

  /// Last night's [sleep] is time in bed (no wearable), not measured sleep.
  final bool sleepInBed;
  final DateTime? healthTime;
  final bool isFromCache;
  final int priorNights;

  /// Recorded nights in the window, for the energy forecast.
  final List<SleepPeriod> sleepNights;
}
