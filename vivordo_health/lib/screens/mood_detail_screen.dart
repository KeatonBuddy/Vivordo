import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';
import 'package:intl/intl.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import 'package:vivordo_health/src/utils/detail_insights.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/widgets/metric_day_breakdown.dart';

import 'package:vivordo_health/src/utils/smooth_chart_path.dart';
import '../src/utils/chart_text.dart';
import 'metric_history_screen.dart';

class MoodDetailScreen extends StatefulWidget {
  const MoodDetailScreen({super.key});

  @override
  State<MoodDetailScreen> createState() => _MoodDetailScreenState();
}

class _MoodDetailScreenState extends State<MoodDetailScreen> {
  @override
  void initState() {
    super.initState();
    MetricHistoryView.preload();
  }

  static const _moodColor = Color(0xFFF59E0B);
  static const _purple = Color(0xFF5B42F3);
  int _rangeIndex = 0;

  int get _rangeDays => switch (_rangeIndex) {
    0 => 1,
    1 => 7,
    _ => 30,
  };
  String get _rangeName => switch (_rangeIndex) {
    0 => 'Daily',
    1 => 'Weekly',
    _ => 'Monthly',
  };

  // Made once: a new stream on each rebuild re-sent the whole range.
  late final _mood = _moodStream();

  Stream<QuerySnapshot<Map<String, dynamic>>> _moodStream() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return const Stream.empty();
    final now = DateTime.now();
    final oldest = now.subtract(const Duration(days: 59));
    return FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .where(
          FieldPath.documentId,
          isGreaterThanOrEqualTo: localDayKey(oldest),
        )
        .where(FieldPath.documentId, isLessThanOrEqualTo: localDayKey(now))
        .orderBy(FieldPath.documentId)
        .snapshots();
  }

  List<_MoodDay> _rangeData(QuerySnapshot<Map<String, dynamic>>? snapshot) {
    final today = DateUtils.dateOnly(DateTime.now());
    if (_rangeIndex == 0) {
      final todayDoc = (snapshot?.docs ?? const [])
          .where((doc) => doc.id == localDayKey(today))
          .firstOrNull;
      final mood = todayDoc?.data()['mood'] as Map?;
      final entries = <_MoodDay>[];
      for (final raw in mood?['entries'] as List? ?? const []) {
        if (raw is! Map || raw['score'] is! num) continue;
        final timestamp = raw['timestamp'];
        final occurredAt = timestamp is Timestamp
            ? timestamp.toDate()
            : DateTime.tryParse(timestamp?.toString() ?? '') ?? today;
        entries.add(_MoodDay(occurredAt, (raw['score'] as num).round()));
      }
      entries.sort((a, b) => a.date.compareTo(b.date));
      if (entries.isNotEmpty) return entries;
      final average = (mood?['avg'] as num?)?.round();
      return average == null ? const [] : [_MoodDay(today, average)];
    }

    final values = <String, int>{};
    for (final doc in snapshot?.docs ?? const []) {
      values[doc.id] =
          ((doc.data()['mood'] as Map?)?['avg'] as num?)?.round() ?? 0;
    }
    return List.generate(_rangeDays, (index) {
      final date = today.subtract(Duration(days: _rangeDays - index - 1));
      return _MoodDay(date, values[localDayKey(date)] ?? 0);
    });
  }

  List<int> _usualValues(QuerySnapshot<Map<String, dynamic>>? snapshot) {
    final cutoff = DateUtils.dateOnly(
      DateTime.now(),
    ).subtract(Duration(days: _rangeDays));
    return (snapshot?.docs ?? const [])
        .where((doc) {
          final date = DateTime.tryParse(doc.id);
          return date != null && date.isBefore(cutoff);
        })
        // Days without a check-in aren't a mood of 0.
        .map((doc) => ((doc.data()['mood'] as Map?)?['avg'] as num?)?.round())
        .whereType<int>()
        .toList();
  }

  /// Each day's average mood by date, for the insight.
  DayValues _dayValues(QuerySnapshot<Map<String, dynamic>>? snapshot) => {
    for (final doc in snapshot?.docs ?? const [])
      if (((doc.data()['mood'] as Map?)?['avg'] as num?) case final v?)
        ?DateTime.tryParse(doc.id): v.toDouble(),
  };

  /// Today's check-ins, oldest first.
  List<MoodCheckIn> _todayCheckIns(
    QuerySnapshot<Map<String, dynamic>>? snapshot,
  ) {
    final today = localDayKey(DateTime.now());
    final mood =
        (snapshot?.docs ?? const [])
                .where((doc) => doc.id == today)
                .firstOrNull
                ?.data()['mood']
            as Map?;
    return [
      for (final raw in mood?['entries'] as List? ?? const [])
        if (raw is Map && raw['score'] is num && raw['timestamp'] is Timestamp)
          MoodCheckIn(
            (raw['timestamp'] as Timestamp).toDate(),
            (raw['score'] as num).toDouble(),
            raw['label'] as String?,
          ),
    ]..sort((a, b) => a.at.compareTo(b.at));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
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
          'Mood',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _mood,
        builder: (context, snapshot) {
          // 6M and Y read the lifetime history instead; the stream stays
          // subscribed so going back to D/W/M is instant.
          if (_rangeIndex > 2) {
            return MetricHistoryView(
              metric: HistoryMetric.mood,
              months: _rangeIndex == 3 ? 6 : 12,
              header: _rangeSelector(),
            );
          }
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(child: CupertinoActivityIndicator());
          }
          final data = _rangeData(snapshot.data);
          final usualValues = _usualValues(snapshot.data);
          final since = localDayKey(
            DateTime.now().subtract(const Duration(days: 28)),
          );
          return _buildContent(
            data,
            usualValues,
            // The chart's band: the last 28 days, whatever range is showing.
            usualRange([
              for (final doc in snapshot.data?.docs ?? const [])
                if (doc.id.compareTo(since) >= 0)
                  ?((doc.data()['mood'] as Map?)?['avg'] as num?)?.toDouble(),
            ]),
            moodInsight(
              values: _dayValues(snapshot.data),
              todayCheckIns: _todayCheckIns(snapshot.data),
              today: DateTime.now(),
              rangeDays: _rangeDays,
              time: (t) => DateFormat('h:mm a').format(t),
            ),
          );
        },
      ),
    );
  }

  Widget _buildContent(
    List<_MoodDay> data,
    List<int> usualValues,
    (double, double)? band,
    DetailInsight insight,
  ) {
    final recorded = data.where((day) => day.moodScore > 0).toList();
    final total = recorded.fold<int>(0, (total, day) => total + day.moodScore);
    final average = recorded.isEmpty ? 0 : (total / recorded.length).round();
    final usual = usualValues.isEmpty
        ? null
        : usualValues.reduce((a, b) => a + b) / usualValues.length;
    final change = usual == null || usual == 0
        ? null
        : ((average - usual) / usual * 100).round();
    final updated = DateFormat('h:mm a').format(DateTime.now());

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Text(
              'Updated $updated',
              style: TextStyle(color: context.vivordoColors.textSecondary),
            ),
          ),
          const SizedBox(height: 18),
          _rangeSelector(),
          const SizedBox(height: 18),
          // W and M use the same card as 6M and Y, so the bars morph.
          if (_rangeIndex == 0) ...[
            _summaryCard(average, change, recorded.length),
            const SizedBox(height: 26),
            Text(
              '$_rangeName trend',
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            _chartCard(data, usual, band),
          ] else
            MetricChartCard(
              label: 'Average mood',
              number: average == 0 ? '–' : '$average',
              unit: average == 0 ? '' : _moodLabel(average),
              range:
                  '${dayRangeText(data.first.date)} · ${recorded.length} '
                  '${recorded.length == 1 ? 'check-in' : 'check-ins'}',
              note: change == null
                  ? null
                  : Text(
                      '${change >= 0 ? '↑' : '↓'} ${change.abs()}% vs your usual',
                      style: TextStyle(
                        color: change >= 0
                            ? context.vivordoColors.success
                            : context.vivordoColors.danger,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
              chart: _barCard(data, band),
              caption:
                  "Each bar is a day's mood."
                  '${band == null ? '' : ' The band is your usual range over the last 28 days.'}'
                  ' The solid bar is your best day.',
            ),
          if (_rangeIndex != 0) ...[
            const SizedBox(height: 26),
            const Text(
              'By day',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            // No goal for mood: each day's line is its score out of 100.
            // The tick and the note use the chart's 28-day usual band, so
            // a day reads the same in W and M.
            MetricDayBreakdown(
              month: _rangeIndex == 2,
              color: _moodColor,
              mark: band == null ? null : (band.$1 + band.$2) / 2,
              scaleMax: 100,
              compact: HistoryMetric.mood.compact,
              selected: _day,
              onSelected: _pick,
              days: [
                for (final day in data)
                  (
                    date: day.date,
                    value: day.moodScore.toDouble(),
                    text: day.moodScore == 0
                        ? 'No entry'
                        : '${_moodEmoji(day.moodScore)} ${_moodLabel(day.moodScore)}',
                    note: day.moodScore == 0 || band == null
                        ? ''
                        : day.moodScore > band.$2
                        ? 'Above usual'
                        : day.moodScore < band.$1
                        ? 'Below usual'
                        : 'About usual',
                    met: false,
                    hours: null,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 26),
          const Text(
            'Insight',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 10),
          _insightCard(insight),
        ],
      ),
    );
  }

  Widget _rangeSelector() => AppSegmented<int>(
    segments: const {0: 'D', 1: 'W', 2: 'M', 3: '6M', 4: 'Y'},
    value: _rangeIndex,
    onChanged: (index) => setState(() {
      _rangeIndex = index;
      _day = null;
    }),
  );

  Widget _summaryCard(int average, int? change, int checkIns) {
    return _card(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _iconBubble(CupertinoIcons.smiley, _moodColor),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$_rangeName mood',
                      style: TextStyle(
                        color: context.vivordoColors.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      average == 0 ? 'No data' : _moodLabel(average),
                      style: TextStyle(
                        fontSize: average == 0 ? 30 : 42,
                        height: 1.15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      average == 0
                          ? 'Log a mood to begin your trend'
                          : '$average/100 average · $checkIns ${checkIns == 1 ? 'check-in' : 'check-ins'}',
                      style: TextStyle(
                        color: context.vivordoColors.textSecondary,
                        fontSize: 16,
                      ),
                    ),
                    if (change != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        '${change >= 0 ? '↑' : '↓'} ${change.abs()}% vs your usual',
                        style: TextStyle(
                          color: change >= 0
                              ? context.vivordoColors.success
                              : context.vivordoColors.danger,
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
        ],
      ),
    );
  }

  Widget _chartCard(
    List<_MoodDay> data,
    double? usual,
    (double, double)? band,
  ) {
    if (_rangeIndex != 0) return _barCard(data, band);
    const maxY = 100.0;
    return _card(
      padding: const EdgeInsets.fromLTRB(10, 18, 10, 8),
      child: SizedBox(
        height: 245,
        child: _MoodChart(
          values: data.map((day) => day.moodScore.toDouble()).toList(),
          labels: data.map((day) => _chartLabel(day.date)).toList(),
          dates: data.map((day) => day.date).toList(),
          maxY: maxY,
          usual: usual,
          showDataPoints: _rangeIndex == 0,
        ),
      ),
    );
  }

  /// W and M: a bar per day's mood, like the 6M and Y views.
  Widget _barCard(List<_MoodDay> data, (double, double)? band) {
    final values = [for (final day in data) day.moodScore.toDouble()];
    final best = bestBar(values);
    return MetricBarChart(
      selected: _day,
      onSelected: _pick,
      values: values,
      labels: dayBarLabels([for (final day in data) day.date]),
      tooltips: [
        for (final day in data)
          '${DateFormat('EEE, MMM d').format(day.date)}\n'
              '${HistoryMetric.mood.format(day.moodScore.toDouble())}',
      ],
      best: best,
      usual: band,
      color: HistoryMetric.mood.color,
      summary: best == null
          ? 'Last ${data.length} days: no mood logged.'
          : 'Mood for the last ${data.length} days. Best on '
                '${DateFormat('EEEE, MMMM d').format(data[best].date)}.',
    );
  }

  String _chartLabel(DateTime date) => _rangeIndex == 2
      ? DateFormat('M/d').format(date)
      : _rangeIndex == 0
      ? DateFormat('h a').format(date)
      : DateFormat('E').format(date);

  /// The day picked in the chart or in "By day" (an index into the range's
  /// days); both show the same one.
  int? _day;

  void _pick(int? day) => setState(() => _day = day);

  Widget _insightCard(DetailInsight insight) {
    final (icon, color) = insightStyle(insight.tone);
    return _card(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          _iconBubble(icon, color),
          const SizedBox(width: 14),
          Expanded(
            child: Text(insight.text, style: const TextStyle(fontSize: 16)),
          ),
        ],
      ),
    );
  }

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

  Widget _iconBubble(IconData icon, Color color) => Container(
    width: 54,
    height: 54,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .1),
      shape: BoxShape.circle,
    ),
    child: Icon(icon, color: color, size: 29),
  );

  String _moodLabel(int score) => switch (score) {
    >= 90 => 'Great',
    >= 65 => 'Good',
    >= 40 => 'Okay',
    >= 20 => 'Low',
    _ => 'Stressed',
  };

  String _moodEmoji(int score) => switch (score) {
    >= 90 => '😄',
    >= 65 => '🙂',
    >= 40 => '😐',
    >= 20 => '☹️',
    _ => '😣',
  };
}

class _MoodDay {
  const _MoodDay(this.date, this.moodScore);
  final DateTime date;
  final int moodScore;
}

class _MoodChart extends StatefulWidget {
  const _MoodChart({
    required this.values,
    required this.labels,
    required this.dates,
    required this.maxY,
    required this.usual,
    required this.showDataPoints,
  });
  final List<double> values;
  final List<String> labels;
  final List<DateTime> dates;
  final double maxY;
  final double? usual;
  final bool showDataPoints;

  @override
  State<_MoodChart> createState() => _MoodChartState();
}

class _MoodChartState extends State<_MoodChart> {
  int? selected;

  void _select(double x, double width) {
    if (widget.values.isEmpty) return;
    const left = 38.0;
    final chartWidth = width - left;
    final index = widget.values.length == 1
        ? 0
        : (((x - left) / chartWidth) * (widget.values.length - 1))
              .round()
              .clamp(0, widget.values.length - 1);
    if (selected == index) return;
    HapticFeedback.selectionClick();
    setState(() => selected = index);
  }

  @override
  void didUpdateWidget(covariant _MoodChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.values, widget.values)) selected = null;
  }

  /// What the line shows, for VoiceOver: the average, low and high.
  /// Data points are shown only for the day view, one per check-in.
  String get _summary {
    final v = widget.values;
    if (v.isEmpty) return 'Mood: no check-ins yet.';
    final average = v.reduce((a, b) => a + b) / v.length;
    var low = 0, high = 0;
    for (var i = 1; i < v.length; i++) {
      if (v[i] < v[low]) low = i;
      if (v[i] > v[high]) high = i;
    }
    final day = widget.showDataPoints;
    final when = DateFormat(
      day
          ? 'h:mm a'
          : v.length <= 7
          ? 'EEEE'
          : 'MMM d',
    );
    final at = day ? 'at' : 'on';
    return 'Mood, ${v.length} ${day ? 'check-ins' : 'days'}: '
        'average ${average.round()} out of 100, '
        'lowest ${v[low].round()} $at ${when.format(widget.dates[low])}, '
        'highest ${v[high].round()} $at ${when.format(widget.dates[high])}.';
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: _summary,
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (event) =>
              _select(event.localPosition.dx, constraints.maxWidth),
          onHorizontalDragUpdate: (event) =>
              _select(event.localPosition.dx, constraints.maxWidth),
          child: CustomPaint(
            size: Size.infinite,
            painter: _MoodChartPainter(
              values: widget.values,
              labels: widget.labels,
              dates: widget.dates,
              maxY: widget.maxY,
              usual: widget.usual,
              showDataPoints: widget.showDataPoints,
              selected: selected,
              dark: Theme.of(context).brightness == Brightness.dark,
            ),
          ),
        ),
      ),
    ),
  );
}

class _MoodChartPainter extends CustomPainter {
  const _MoodChartPainter({
    required this.values,
    required this.labels,
    required this.dates,
    required this.maxY,
    required this.usual,
    required this.showDataPoints,
    required this.selected,
    required this.dark,
  });
  final List<double> values;
  final List<String> labels;
  final List<DateTime> dates;
  final double maxY;
  final double? usual;
  final bool showDataPoints;
  final int? selected;
  final bool dark;
  static const left = 38.0;

  @override
  void paint(Canvas canvas, Size size) {
    const bottom = 25.0;
    final height = size.height - bottom;
    final width = size.width - left;
    final grid = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: .08)
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = height * i / 4;
      canvas.drawLine(Offset(left, y), Offset(size.width, y), grid);
      _text(canvas, _compact(maxY * (1 - i / 4)), Offset(0, y - 6), 10);
    }
    if (values.isEmpty) return;
    final points = List.generate(values.length, (i) {
      final x = values.length == 1
          ? left + width / 2
          : left + width * i / (values.length - 1);
      return Offset(x, height * (1 - (values[i] / maxY).clamp(0.0, 1.0)));
    });
    final usualValue = usual;
    if (usualValue != null) {
      final y = height * (1 - (usualValue / maxY).clamp(0.0, 1.0));
      canvas.drawLine(
        Offset(left, y),
        Offset(size.width, y),
        Paint()
          ..color = Colors.grey
          ..strokeWidth = 1.2,
      );
    }
    final line = smoothChartPath(points);
    final fill = Path.from(line)
      ..lineTo(points.last.dx, height)
      ..lineTo(points.first.dx, height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = ui.Gradient.linear(Offset.zero, Offset(0, height), [
          const Color(0xFFF59E0B).withValues(alpha: .24),
          const Color(0xFFF59E0B).withValues(alpha: 0),
        ]),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = const Color(0xFFF59E0B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    for (var i = 0; i < points.length; i++) {
      if (showDataPoints) {
        canvas.drawCircle(points[i], 5, Paint()..color = Colors.white);
        canvas.drawCircle(
          points[i],
          3.5,
          Paint()..color = const Color(0xFFF59E0B),
        );
      }
      if (values.length <= 10 || i % 5 == 0 || i == values.length - 1) {
        _centerText(canvas, labels[i], Offset(points[i].dx, height + 7), 9);
      }
    }
    final index = selected;
    if (index != null && index < points.length) {
      final point = points[index];
      canvas.drawLine(
        Offset(point.dx, 0),
        Offset(point.dx, height),
        Paint()
          ..color = const Color(0xFFF59E0B).withValues(alpha: .2)
          ..strokeWidth = 1,
      );
      final label =
          '${DateFormat('MMM d').format(dates[index])}\n${_moodName(values[index])} · ${values[index].round()}/100';
      final painter = TextPainter(
        textScaler: chartTextScaler,
        text: TextSpan(
          text: label,
          style: TextStyle(
            color: dark ? Colors.white : Colors.black,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: ui.TextDirection.ltr,
      )..layout();
      final boxWidth = painter.width + 18;
      final boxHeight = painter.height + 14;
      final x = (point.dx - boxWidth / 2).clamp(left, size.width - boxWidth);
      final y = (point.dy - boxHeight - 12).clamp(0.0, height - boxHeight);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, boxWidth, boxHeight),
          const Radius.circular(8),
        ),
        Paint()..color = dark ? const Color(0xFF302B48) : Colors.white,
      );
      painter.paint(canvas, Offset(x + 9, y + 7));
    }
  }

  static String _compact(double value) =>
      value >= 1000 ? '${(value / 1000).round()}K' : value.round().toString();

  static String _moodName(double score) => switch (score.round()) {
    >= 90 => 'Great',
    >= 65 => 'Good',
    >= 40 => 'Okay',
    >= 20 => 'Low',
    _ => 'Stressed',
  };

  void _text(Canvas canvas, String value, Offset offset, double size) {
    final painter = TextPainter(
      textScaler: chartTextScaler,
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontSize: size,
          color: dark ? Colors.white54 : Colors.black45,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
    )..layout();
    painter.paint(canvas, offset);
  }

  void _centerText(Canvas canvas, String value, Offset offset, double size) {
    final painter = TextPainter(
      textScaler: chartTextScaler,
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontSize: size,
          color: dark ? Colors.white54 : Colors.black45,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(offset.dx - painter.width / 2, offset.dy));
  }

  @override
  bool shouldRepaint(covariant _MoodChartPainter oldDelegate) =>
      !listEquals(values, oldDelegate.values) ||
      selected != oldDelegate.selected ||
      maxY != oldDelegate.maxY ||
      showDataPoints != oldDelegate.showDataPoints ||
      dark != oldDelegate.dark;
}
