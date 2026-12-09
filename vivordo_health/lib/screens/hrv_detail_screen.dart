import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:vivordo_health/src/services/achievement_inputs.dart';
import 'package:vivordo_health/src/services/achievement_service.dart';
import 'package:vivordo_health/src/utils/detail_insights.dart';
import 'package:vivordo_health/src/utils/hrv.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';
import 'package:vivordo_health/widgets/metric_day_breakdown.dart';

import 'metric_history_screen.dart';
import '../widgets/card_carry.dart';

const _green = Color(0xFF34C759);
const _purple = Color(0xFF5B42F3);

/// A day's HRV readings by kind, from the lifetime history.
Map<String, double> hrvOfDay(AchievementMetricDay day) => hrvReadings({
  'hrv': {'avg': day.hrvSdnn},
  'hrv_rmssd': {'avg': day.hrvRmssd, 'source': day.hrvRmssdSource},
});

/// HRV by day in one kind: the connected wearable's if it has any, else
/// Apple Watch's (hrvKinds order). Null without any HRV.
({String kind, Map<DateTime, double> days})? hrvHistory(
  Map<String, AchievementMetricDay> history,
) {
  final byDay = {
    for (final MapEntry(:key, :value) in history.entries)
      ?DateTime.tryParse(key): hrvOfDay(value),
  };
  final kind = hrvKinds
      .where((k) => byDay.values.any((day) => day.containsKey(k)))
      .firstOrNull;
  if (kind == null) return null;
  return (
    kind: kind,
    days: {
      for (final MapEntry(:key, :value) in byDay.entries) key: ?value[kind],
    },
  );
}

/// Heart rate variability: today against your normal (D), each day of the
/// week or month (W, M), and the lifetime history (6M, Y). "Usual" is
/// within 5% of your normal, as on Home's Capacity card.
class HrvDetailScreen extends StatefulWidget {
  const HrvDetailScreen({super.key, this.initialRange = 1});

  /// The range it opens on: 0 is Day, 1 Week. A tile opens it on Day,
  /// where the tile's own number is.
  final int initialRange;

  @override
  State<HrvDetailScreen> createState() => _HrvDetailScreenState();
}

class _HrvDetailScreenState extends State<HrvDetailScreen> {
  late final _history = AchievementService.activityHistory();
  late int _rangeIndex = widget.initialRange;

  /// The day picked in the chart or in "By day"; both show the same one.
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
      title: const Text('HRV', style: TextStyle(fontWeight: FontWeight.w800)),
    ),
    body: FutureBuilder<Map<String, AchievementMetricDay>>(
      future: _history,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _scroll([_message("Couldn't load your HRV.")]);
        }
        if (!snapshot.hasData) {
          return const Center(child: CupertinoActivityIndicator());
        }
        final hrv = hrvHistory(snapshot.data!);
        if (hrv == null) {
          return _scroll([
            _message(
              'No HRV yet. It comes from Apple Watch, WHOOP or Fitbit: '
              'connect one in Settings to see it here.',
            ),
          ]);
        }
        final normal = hrvNormal(hrv.days, _today);
        final band = normal == null ? null : (normal * .95, normal * 1.05);
        if (_rangeIndex > 2) {
          return MetricHistoryView(
            metric: HistoryMetric.hrv,
            months: _rangeIndex == 3 ? 6 : 12,
            header: _rangeSelector(),
            valueOf: (day) => hrvOfDay(day)[hrv.kind],
            usual: band,
          );
        }
        return _scroll([
          if (_rangeIndex == 0)
            CarryTarget(
              CarryPart.card,
              child: _todayCard(hrv.kind, hrv.days, normal),
            )
          else ...[
            _rangeCard(hrv.days, band),
            const SizedBox(height: 26),
            _heading('By day'),
            _byDay(hrv.days),
            if (_insight(hrv.days) case final insight?) ...[
              const SizedBox(height: 26),
              _heading('Insight'),
              _insightCard(insight),
            ],
          ],
          const SizedBox(height: 26),
          _heading('About HRV'),
          _aboutCard(hrv.kind),
        ]);
      },
    ),
  );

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

  List<DateTime> get _dates {
    final count = _rangeIndex == 1 ? 7 : 30;
    return [
      for (var i = count - 1; i >= 0; i--) _today.subtract(Duration(days: i)),
    ];
  }

  /// "About your normal" for [value] on [day], or null while learning it.
  String? _versus(Map<DateTime, double> days, double value, DateTime day) {
    final normal = hrvNormal(days, day);
    return normal == null
        ? null
        : switch (hrvVersus(value, normal)) {
            'above' => 'Above usual',
            'below' => 'Below usual',
            _ => 'About usual',
          };
  }

  Widget _todayCard(String kind, Map<DateTime, double> days, double? normal) {
    final secondary = context.vivordoColors.textSecondary;
    final latest = days.entries
        .where((e) => !e.key.isAfter(_today))
        .fold<MapEntry<DateTime, double>?>(
          null,
          (a, b) => a == null || b.key.isAfter(a.key) ? b : a,
        );
    final today = latest?.key == _today;
    final readings = days.keys
        .where((d) => d.isBefore(_today))
        .where((d) => !d.isBefore(_today.subtract(const Duration(days: 90))))
        .length;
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
                child: _bubble(CupertinoIcons.waveform_path_ecg, _green),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      today ? "Today's HRV" : 'No reading yet today',
                      style: TextStyle(
                        color: secondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    CarryTarget(
                      CarryPart.number,
                      child: _bigNumber(
                        latest == null ? '–' : '${latest.value.round()}',
                      ),
                    ),
                    Text(
                      latest == null || today
                          ? '${hrvDevice(kind)} · ${hrvWhen(kind)}'
                          : 'Latest ${DateFormat('EEE, MMM d').format(latest.key)} · ${hrvDevice(kind)}',
                      style: TextStyle(color: secondary, fontSize: 16),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      latest == null
                          ? ''
                          : normal == null
                          ? 'Learning your usual · ${readings.clamp(0, 7)} of 7 readings'
                          : _versus(days, latest.value, latest.key) ??
                                'Learning your usual',
                      style: TextStyle(
                        color: secondary,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (latest != null && normal != null) ...[
            const SizedBox(height: 20),
            _gauge(latest.value, normal, days),
          ],
        ],
      ),
    );
  }

  /// Where the latest value sits against the usual band, on a line spanning
  /// the last 28 days' readings.
  Widget _gauge(double value, double normal, Map<DateTime, double> days) {
    final secondary = context.vivordoColors.textSecondary;
    final recent = days.entries
        .where(
          (e) => !e.key.isBefore(_today.subtract(const Duration(days: 28))),
        )
        .map((e) => e.value)
        .followedBy([value, normal * .9, normal * 1.1]);
    final lo = (recent.reduce((a, b) => a < b ? a : b) / 5).floor() * 5.0;
    final hi = (recent.reduce((a, b) => a > b ? a : b) / 5).ceil() * 5.0;
    return LayoutBuilder(
      builder: (context, box) {
        double at(double v) =>
            ((v - lo) / (hi - lo)).clamp(0, 1) * box.maxWidth;
        return Column(
          children: [
            SizedBox(
              height: 18,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 6,
                    child: _track(context.vivordoColors.cardMuted),
                  ),
                  Positioned(
                    left: at(normal * .95),
                    width: at(normal * 1.05) - at(normal * .95),
                    top: 6,
                    child: _track(_green.withValues(alpha: .35)),
                  ),
                  Positioned(
                    left: at(value) - 9,
                    top: 0,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: _green,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: context.vivordoColors.card,
                          width: 3,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '${lo.round()}',
                  style: TextStyle(fontSize: 12, color: secondary),
                ),
                const Spacer(),
                Text(
                  'Usual ${(normal * .95).round()}–${(normal * 1.05).round()} ms',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: secondary,
                  ),
                ),
                const Spacer(),
                Text(
                  '${hi.round()}',
                  style: TextStyle(fontSize: 12, color: secondary),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _track(Color color) => Container(
    height: 6,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(3),
    ),
  );

  Widget _rangeCard(Map<DateTime, double> days, (double, double)? band) {
    final dates = _dates;
    final values = [for (final d in dates) days[d] ?? 0.0];
    final measured = values.where((v) => v > 0).toList();
    final average = measured.isEmpty
        ? null
        : measured.reduce((a, b) => a + b) / measured.length;
    final normal = hrvNormal(days, _today);
    final best = bestBar(values);
    return MetricChartCard(
      label: 'Daily average',
      number: average == null ? '–' : '${average.round()}',
      unit: average == null ? '' : 'ms',
      range: dayRangeText(dates.first),
      note: average == null || normal == null
          ? null
          : Text(
              switch (hrvVersus(average, normal)) {
                'above' => 'Above your usual',
                'below' => 'Below your usual',
                _ => 'About your usual',
              },
              style: TextStyle(
                color: context.vivordoColors.textSecondary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
      chart: MetricBarChart(
        selected: _day,
        onSelected: _pick,
        values: values,
        labels: dayBarLabels(dates),
        tooltips: [
          for (final (i, d) in dates.indexed)
            '${DateFormat('EEE, MMM d').format(d)}\n'
                '${values[i] > 0 ? '${values[i].round()} ms' : 'No reading'}',
        ],
        best: best,
        usual: band,
        fromLowest: true,
        color: _green,
        summary: best == null
            ? 'Last ${dates.length} days: no HRV.'
            : 'HRV for the last ${dates.length} days. Highest on '
                  '${DateFormat('EEEE, MMMM d').format(dates[best])} at '
                  '${values[best].round()} ms.',
      ),
      caption:
          "Each bar is a day's HRV."
          '${band == null ? '' : ' The band is your usual: within 5% of your normal over the last 90 days.'}'
          '${best == null ? '' : ' The solid bar is your highest day.'}',
    );
  }

  Widget _byDay(Map<DateTime, double> days) {
    final dates = _dates;
    final values = [for (final d in dates) days[d]];
    final measured = values.whereType<double>();
    final normal = hrvNormal(days, _today);
    return MetricDayBreakdown(
      month: _rangeIndex == 2,
      color: _green,
      mark: normal,
      scaleMin: measured.isEmpty
          ? 0
          : measured.reduce((a, b) => a < b ? a : b) - 5,
      scaleMax: measured.isEmpty
          ? 1
          : measured.reduce((a, b) => a > b ? a : b) + 3,
      compact: HistoryMetric.hrv.compact,
      selected: _day,
      onSelected: _pick,
      days: [
        for (final (i, d) in dates.indexed)
          (
            date: d,
            value: values[i] ?? 0,
            text: values[i] == null ? 'No reading' : '${values[i]!.round()} ms',
            note: values[i] == null ? '' : _versus(days, values[i]!, d) ?? '',
            met: false,
            hours: null,
          ),
      ],
    );
  }

  void _pick(int? day) => setState(() => _day = day);

  /// How many days sat in your usual, and the lowest one.
  DetailInsight? _insight(Map<DateTime, double> days) {
    final judged = [
      for (final d in _dates)
        if (days[d] case final v?)
          if (hrvNormal(days, d) case final n?) (date: d, value: v, normal: n),
    ];
    if (judged.length < 3) return null;
    final usual = judged.where((j) => hrvVersus(j.value, j.normal) == 'about');
    final low = judged.reduce(
      (a, b) => b.value / b.normal < a.value / a.normal ? b : a,
    );
    final lowWord = hrvVersus(low.value, low.normal);
    return DetailInsight(
      'In your usual range on ${usual.length} of ${judged.length} days.'
      '${lowWord == 'below' ? ' Lowest on ${DateFormat('EEEE').format(low.date)} at ${low.value.round()} ms; short sleep, hard training, alcohol or illness can pull it down.' : ''}',
      usual.length * 2 >= judged.length
          ? InsightTone.good
          : InsightTone.concern,
    );
  }

  Widget _aboutCard(String kind) {
    final secondary = context.vivordoColors.textSecondary;
    final device = hrvDevice(kind);
    return _card(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'The small changes in time between heartbeats',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          const Text(
            'Higher than your usual generally means your body has recovered. '
            'Lower often follows short sleep, hard training, alcohol, illness '
            'or stress.',
            style: TextStyle(fontSize: 15, height: 1.4),
          ),
          const SizedBox(height: 10),
          Text(
            'Devices measure HRV differently, so Vivordo only compares your '
            '$device readings with each other. $device measures it '
            '${kind == 'sdnn' ? 'during the day (SDNN)' : 'overnight (RMSSD)'}.',
            style: TextStyle(fontSize: 13, height: 1.4, color: secondary),
          ),
        ],
      ),
    );
  }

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

  Widget _bigNumber(String number) => Text.rich(
    TextSpan(
      text: number,
      children: [
        TextSpan(
          text: ' ms',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: context.vivordoColors.textSecondary,
          ),
        ),
      ],
    ),
    style: const TextStyle(
      fontSize: 40,
      height: 1.15,
      fontWeight: FontWeight.w900,
    ),
  );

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
