import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:vivordo_health/src/services/achievement_inputs.dart';
import 'package:vivordo_health/src/services/achievement_service.dart';
import 'package:vivordo_health/src/utils/detail_insights.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';

import 'metric_history_screen.dart';
import 'physical_health_screen.dart' show scoresDailyStream;
import '../widgets/card_carry.dart';

const _cyan = Color(0xFF06B6D4);
const _purple = Color(0xFF5B42F3);

/// "Above average for your age": the levels Physical Health uses
/// (physical_health_view.dart), against the median for your age and sex.
String vo2Level(double value, double normal) => value >= normal * 1.2
    ? 'Excellent'
    : value >= normal * 1.05
    ? 'Above average'
    : value >= normal * .95
    ? 'Average'
    : 'Below average';

/// VO₂ max: the latest reading against your age (every range), then today
/// (D), this week's readings (W), the month's (M) and the lifetime history
/// (6M, Y). It moves over months, so the screen opens on 6M.
class Vo2MaxDetailScreen extends StatefulWidget {
  const Vo2MaxDetailScreen({super.key});

  @override
  State<Vo2MaxDetailScreen> createState() => _Vo2MaxDetailScreenState();
}

class _Vo2MaxDetailScreenState extends State<Vo2MaxDetailScreen> {
  late final _history = AchievementService.activityHistory();
  // Two weeks is plenty to find the latest Physical Health details.
  late final _scores = scoresDailyStream(14);
  int _rangeIndex = 3;
  int? _day;

  @override
  void initState() {
    super.initState();
    MetricHistoryView.preload();
  }

  DateTime get _today => DateUtils.dateOnly(DateTime.now());

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.vivordoColors.page,
    appBar: AppBar(
      backgroundColor: context.vivordoColors.page,
      elevation: 0,
      centerTitle: true,
      leading: IconButton(
        tooltip: 'Back',
        onPressed: () => Navigator.pop(context),
        icon: const Icon(CupertinoIcons.back),
        color: _purple,
      ),
      title: const Text(
        'VO₂ max',
        style: TextStyle(fontWeight: FontWeight.w800),
      ),
    ),
    body: FutureBuilder<Map<String, AchievementMetricDay>>(
      future: _history,
      builder: (context, history) =>
          StreamBuilder<Map<String, Map<String, dynamic>>>(
            stream: _scores,
            builder: (context, scores) {
              if (history.hasError) {
                return _scroll([_message("Couldn't load your VO₂ max.")]);
              }
              if (!history.hasData) {
                return const Center(child: CupertinoActivityIndicator());
              }
              final readings = {
                for (final MapEntry(:key, :value) in history.data!.entries)
                  if ((DateTime.tryParse(key), value.vo2Max) case (
                    final date?,
                    final v?,
                  ) when v > 0)
                    date: v.toDouble(),
              };
              final details = _latestDetails(scores.data);
              final hero = CarryTarget(
                CarryPart.card,
                child: _hero(readings, details),
              );
              if (_rangeIndex > 2) {
                return MetricHistoryView(
                  metric: HistoryMetric.vo2Max,
                  months: _rangeIndex == 3 ? 6 : 12,
                  header: Column(
                    children: [
                      _rangeSelector(),
                      const SizedBox(height: 18),
                      hero,
                    ],
                  ),
                );
              }
              final source = details?['vo2Source'];
              return _scroll([
                hero,
                const SizedBox(height: 26),
                ...switch (_rangeIndex) {
                  0 => _todayView(readings),
                  1 => _weekView(readings),
                  _ => _monthView(readings),
                },
                if (source == 'apple_health') ...[
                  const SizedBox(height: 8),
                  Text(
                    'Apple Watch measures VO₂ max on outdoor walks, runs and '
                    'hikes with GPS.',
                    style: TextStyle(
                      fontSize: 13,
                      color: context.vivordoColors.textSecondary,
                    ),
                  ),
                ],
                if (_insight(readings, details) case final insight?) ...[
                  const SizedBox(height: 26),
                  _heading('Insight'),
                  _insightCard(insight),
                ],
                const SizedBox(height: 26),
                _heading('About VO₂ max'),
                _aboutCard(),
              ]);
            },
          ),
    ),
  );

  /// The newest scores day with Physical Health's details.
  Map? _latestDetails(Map<String, Map<String, dynamic>>? scores) {
    final keys = (scores?.keys.toList() ?? [])..sort();
    for (final key in keys.reversed) {
      if (scores![key]?['physical']?['details'] case final Map details) {
        return details;
      }
    }
    return null;
  }

  Widget _scroll(List<Widget> children) => ListView(
    physics: const BouncingScrollPhysics(),
    padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
    children: [_rangeSelector(), const SizedBox(height: 18), ...children],
  );

  Widget _rangeSelector() => AppSegmented<int>(
    segments: const {0: 'D', 1: 'W', 2: 'M', 3: '6M', 4: 'Y'},
    value: _rangeIndex,
    onChanged: (index) => setState(() {
      _rangeIndex = index;
      _day = null;
    }),
  );

  String _device(Map? details) => switch (details?['vo2Source']) {
    'fitbit' => 'Fitbit',
    'apple_health' => 'Apple Watch',
    _ => 'your watch',
  };

  MapEntry<DateTime, double>? _latest(Map<DateTime, double> readings) =>
      readings.entries.fold<MapEntry<DateTime, double>?>(
        null,
        (a, b) => a == null || b.key.isAfter(a.key) ? b : a,
      );

  /// The latest reading (or Physical Health's estimate without one) and
  /// where it sits for your age.
  Widget _hero(Map<DateTime, double> readings, Map? details) {
    final secondary = context.vivordoColors.textSecondary;
    final latest = _latest(readings);
    final estimate = details?['vo2Source'] == 'estimate'
        ? (details?['vo2Max'] as num?)?.toDouble()
        : null;
    final value = latest?.value ?? estimate;
    final normal = (details?['vo2Normal'] as num?)?.toDouble();
    if (value == null) {
      return _card(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            CarryTarget(
              CarryPart.icon,
              child: _bubble(CupertinoIcons.speedometer, _cyan),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'No VO₂ max yet',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Apple Watch measures it on outdoor walks, runs and '
                    'hikes. Without one, add your age, sex, height and '
                    'weight in Settings for an estimate.',
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.35,
                      color: secondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    final level = normal == null ? null : vo2Level(value, normal);
    return _card(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CarryTarget(
                CarryPart.icon,
                child: _bubble(CupertinoIcons.speedometer, _cyan),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      latest == null ? 'Estimate' : 'Latest',
                      style: TextStyle(
                        color: secondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    CarryTarget(
                      CarryPart.number,
                      child: Text.rich(
                        TextSpan(
                          text: latest == null
                              ? '≈ ${value.round()}'
                              : value.toStringAsFixed(1),
                          children: [
                            TextSpan(
                              text: ' ml/kg/min',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: secondary,
                              ),
                            ),
                          ],
                        ),
                        style: const TextStyle(
                          fontSize: 40,
                          height: 1.15,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    Text(
                      latest == null
                          ? 'From your age, sex, height, weight and activity'
                          : '${DateFormat('MMM d').format(latest.key)} · '
                                '${_device(details)}',
                      style: TextStyle(color: secondary, fontSize: 16),
                    ),
                    if (level != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        '$level for your age',
                        style: const TextStyle(
                          color: _cyan,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (normal != null) ...[
            const SizedBox(height: 22),
            _scale(value, normal, level!),
            const SizedBox(height: 10),
            Text(
              level == 'Excellent'
                  ? 'In the top band for your age.'
                  : 'Excellent for your age starts at '
                        '${(normal * 1.2).toStringAsFixed(1)}.',
              style: TextStyle(fontSize: 13, color: secondary),
            ),
          ],
        ],
      ),
    );
  }

  /// The four levels for your age as one line, with you on it.
  Widget _scale(double value, double normal, String level) {
    final secondary = context.vivordoColors.textSecondary;
    final lo = normal * .8, hi = normal * 1.35;
    final bands = [
      ('Below average', lo, normal * .95, const Color(0xFFE5484D)),
      ('Average', normal * .95, normal * 1.05, const Color(0xFFE08600)),
      ('Above average', normal * 1.05, normal * 1.2, _cyan),
      ('Excellent', normal * 1.2, hi, const Color(0xFF20B26B)),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        double at(double v) =>
            ((v - lo) / (hi - lo)).clamp(0, 1) * box.maxWidth;
        return Column(
          children: [
            SizedBox(
              height: 22,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final (i, b) in bands.indexed)
                    Positioned(
                      left: at(b.$2) + (i == 0 ? 0 : 1.5),
                      width: at(b.$3) - at(b.$2) - (i == 0 || i == 3 ? 1.5 : 3),
                      top: 8,
                      child: Container(
                        height: 6,
                        decoration: BoxDecoration(
                          color: b.$4.withValues(alpha: b.$1 == level ? 1 : .3),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  Positioned(
                    left: at(value) - 11,
                    top: 0,
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: bands.firstWhere((b) => b.$1 == level).$4,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: context.vivordoColors.card,
                          width: 4,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (final b in bands)
                  Expanded(
                    flex: ((b.$3 - b.$2) * 100).round(),
                    child: Text(
                      b.$1,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.2,
                        fontWeight: b.$1 == level
                            ? FontWeight.w800
                            : FontWeight.w500,
                        color: b.$1 == level ? null : secondary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  List<Widget> _todayView(Map<DateTime, double> readings) {
    final secondary = context.vivordoColors.textSecondary;
    final today = readings[_today];
    final latest = _latest(readings);
    final daysAgo = latest == null
        ? null
        : _today.difference(latest.key).inDays;
    return [
      _heading('Today'),
      today != null
          ? _rows([MapEntry(_today, today)])
          : _card(
              padding: const EdgeInsets.all(18),
              child: Row(
                children: [
                  _bubble(CupertinoIcons.clock, secondary),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'No new reading today',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${daysAgo == null ? '' : 'Your last one was ${daysAgo == 1 ? 'yesterday' : '$daysAgo days ago'}. '}'
                          'A brisk outdoor walk or run of 20+ minutes with '
                          'your watch records a new one.',
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.35,
                            color: secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    ];
  }

  /// Readings between [from] and [to] (inclusive), newest first.
  List<MapEntry<DateTime, double>> _between(
    Map<DateTime, double> readings,
    DateTime from,
    DateTime to,
  ) =>
      readings.entries
          .where((e) => !e.key.isBefore(from) && !e.key.isAfter(to))
          .toList()
        ..sort((a, b) => b.key.compareTo(a.key));

  double? _average(List<MapEntry<DateTime, double>> entries) => entries.isEmpty
      ? null
      : entries.map((e) => e.value).reduce((a, b) => a + b) / entries.length;

  List<Widget> _weekView(Map<DateTime, double> readings) {
    final secondary = context.vivordoColors.textSecondary;
    final weekStart = _today.subtract(const Duration(days: 6));
    final week = _between(readings, weekStart, _today);
    final last = _between(
      readings,
      weekStart.subtract(const Duration(days: 7)),
      weekStart.subtract(const Duration(days: 1)),
    );
    final thisAvg = _average(week), lastAvg = _average(last);
    final change = thisAvg == null || lastAvg == null
        ? null
        : thisAvg - lastAvg;
    return [
      _heading('This week'),
      week.isEmpty ? _empty('No readings this week') : _rows(week),
      const SizedBox(height: 8),
      Text(
        '${week.length} reading${week.length == 1 ? '' : 's'} this week'
        '${change == null
            ? '.'
            : change.abs() < .05
            ? ', the same as last week.'
            : ', ${change > 0 ? 'up' : 'down'} ${change.abs().toStringAsFixed(1)} on last week.'}',
        style: TextStyle(fontSize: 13, color: secondary),
      ),
      const SizedBox(height: 26),
      _heading('Last week'),
      last.isEmpty ? _empty('No readings last week') : _rows(last),
    ];
  }

  List<Widget> _monthView(Map<DateTime, double> readings) {
    final dates = [
      for (var i = 29; i >= 0; i--) _today.subtract(Duration(days: i)),
    ];
    final values = [for (final d in dates) readings[d] ?? 0.0];
    final month = _between(readings, dates.first, _today);
    final average = _average(month);
    final best = bestBar(values);
    final first = month.lastOrNull, latest = month.firstOrNull;
    final change = first == null || latest == null || first == latest
        ? null
        : latest.value - first.value;
    return [
      MetricChartCard(
        label: 'Average',
        number: average == null ? '–' : average.toStringAsFixed(1),
        unit: average == null ? '' : 'ml/kg/min',
        range: dayRangeText(dates.first),
        note: change == null
            ? null
            : Text(
                change.abs() < .05
                    ? 'Steady this month'
                    : '${change > 0 ? '↑' : '↓'} ${change.abs().toStringAsFixed(1)} this month',
                style: TextStyle(
                  color: change.abs() < .05
                      ? context.vivordoColors.textSecondary
                      : change > 0
                      ? context.vivordoColors.success
                      : context.vivordoColors.danger,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
        chart: MetricBarChart(
          selected: _day,
          onSelected: (day) => setState(() => _day = day),
          values: values,
          labels: dayBarLabels(dates),
          tooltips: [
            for (final (i, d) in dates.indexed)
              '${DateFormat('EEE, MMM d').format(d)}\n'
                  '${values[i] > 0 ? values[i].toStringAsFixed(1) : 'No reading'}',
          ],
          best: best,
          fromLowest: true,
          color: _cyan,
          summary: best == null
              ? 'Last 30 days: no VO₂ max readings.'
              : 'VO₂ max readings for the last 30 days. Highest on '
                    '${DateFormat('EEEE, MMMM d').format(dates[best])} at '
                    '${values[best].toStringAsFixed(1)}.',
        ),
        caption:
            'Each bar is a reading; days without one are blank.'
            '${best == null ? '' : ' The solid bar is your highest.'}',
      ),
      const SizedBox(height: 26),
      _heading('Readings'),
      month.isEmpty ? _empty('No readings in the last 30 days') : _rows(month),
    ];
  }

  /// Since the first reading in the last 6 months, and what raises it.
  DetailInsight? _insight(Map<DateTime, double> readings, Map? details) {
    final recent = _between(
      readings,
      DateTime(_today.year, _today.month - 6, _today.day),
      _today,
    );
    if (recent.length < 2) return null;
    final change = recent.first.value - recent.last.value;
    final since = DateFormat('MMMM').format(recent.last.key);
    final normal = (details?['vo2Normal'] as num?)?.toDouble();
    final level = normal == null ? null : vo2Level(recent.first.value, normal);
    const tip =
        'Brisk walks or runs of 20+ minutes, twice a week, build cardio '
        'fitness.';
    if (change >= .3) {
      return DetailInsight(
        'Up ${change.toStringAsFixed(1)} since $since. $tip',
        InsightTone.good,
      );
    }
    if (change <= -.3) {
      return DetailInsight(
        'Down ${(-change).toStringAsFixed(1)} since $since. $tip',
        InsightTone.concern,
      );
    }
    return DetailInsight(
      'Steady since $since.'
      '${level == 'Excellent' ? '' : ' $tip'}',
    );
  }

  Widget _rows(List<MapEntry<DateTime, double>> entries) => _card(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
    child: Column(
      children: [
        for (final (i, e) in entries.indexed) ...[
          if (i > 0) Divider(height: 1, color: context.vivordoColors.border),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    DateFormat('EEE, MMM d').format(e.key),
                    style: const TextStyle(fontSize: 16),
                  ),
                ),
                Text(
                  e.value.toStringAsFixed(1),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );

  Widget _empty(String text) => _card(
    padding: const EdgeInsets.all(18),
    child: Text(
      text,
      style: TextStyle(color: context.vivordoColors.textSecondary),
    ),
  );

  Widget _aboutCard() => _card(
    padding: const EdgeInsets.all(18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'How much oxygen your body can use at full effort',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        const Text(
          'One of the strongest signs of cardio fitness. It changes slowly, '
          'over weeks and months, so a single day up or down means little.',
          style: TextStyle(fontSize: 15, height: 1.4),
        ),
        const SizedBox(height: 10),
        Text(
          'It comes from your watch when available, otherwise it is '
          'estimated from your age, sex, height, weight and activity. A '
          'wellness estimate, not a medical assessment.',
          style: TextStyle(
            fontSize: 13,
            height: 1.4,
            color: context.vivordoColors.textSecondary,
          ),
        ),
      ],
    ),
  );

  Widget _insightCard(DetailInsight insight) {
    final (icon, color) = insightStyle(insight.tone);
    return _card(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          _bubble(icon, color),
          const SizedBox(width: 14),
          Expanded(
            child: Text(insight.text, style: const TextStyle(fontSize: 16)),
          ),
        ],
      ),
    );
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(
      text,
      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
    ),
  );

  Widget _message(String text) => Padding(
    padding: const EdgeInsets.all(32),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(color: context.vivordoColors.textSecondary),
    ),
  );

  Widget _card({required Widget child, required EdgeInsets padding}) =>
      Container(
        width: double.infinity,
        padding: padding,
        decoration: BoxDecoration(
          color: context.vivordoColors.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: context.vivordoColors.border),
        ),
        child: child,
      );

  Widget _bubble(IconData icon, Color color) => Container(
    width: 54,
    height: 54,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .1),
      shape: BoxShape.circle,
    ),
    child: Icon(icon, color: color, size: 29),
  );
}
