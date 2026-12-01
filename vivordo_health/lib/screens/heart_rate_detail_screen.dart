import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';
import 'package:vivordo_health/src/services/whoop_ble_heart_rate_service.dart';
import 'package:vivordo_health/src/utils/hrv.dart';
import 'package:vivordo_health/src/utils/detail_insights.dart';
import 'package:vivordo_health/src/utils/heart_rate_history.dart';
import 'package:vivordo_health/src/utils/heart_rate_zones.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:vivordo_health/src/utils/smooth_chart_path.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';
import 'package:vivordo_health/widgets/metric_day_breakdown.dart';

import 'package:vivordo_health/widgets/whoop_source_badge.dart';
import '../src/utils/chart_text.dart';
import 'metric_history_screen.dart';

class HeartRateDetailScreen extends StatefulWidget {
  const HeartRateDetailScreen({super.key});

  @override
  State<HeartRateDetailScreen> createState() => _HeartRateDetailScreenState();
}

class _HeartRateDetailScreenState extends State<HeartRateDetailScreen> {
  static const red = Color(0xFFFF3B4E);
  static const purple = Color(0xFF5B42F3);
  int rangeIndex = 0;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _heartDataStream;

  // Made once: a new stream on each rebuild resubscribed the user document.
  late final _userStream = () {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid == null
        ? null
        : FirebaseFirestore.instance.collection('users').doc(uid).snapshots();
  }();

  static const _storage = FlutterSecureStorage();
  static const _wearableCollapsedKey = 'heart_wearable_card_collapsed';
  // Kept for the app session so reopening the screen doesn't wait on storage.
  static bool? _savedWearableCollapsed;
  bool? _wearableCollapsed = _savedWearableCollapsed;

  @override
  void initState() {
    super.initState();
    MetricHistoryView.preload();
    _heartDataStream = _heartDataSnapshots();
    if (_wearableCollapsed == null) {
      _storage
          .read(key: _wearableCollapsedKey)
          .catchError((Object _) => null)
          .then((value) {
            _savedWearableCollapsed = value == 'true';
            if (mounted) {
              setState(() => _wearableCollapsed = _savedWearableCollapsed);
            }
          });
    }
    unawaited(
      WhoopBleHeartRateService.instance.startIfPaired().catchError(
        (Object _) {},
      ),
    );
    // Persist pending wearable readings without holding up the first frame.
    // The Firestore listener below updates the graph when the write completes.
    unawaited(
      WhoopBleHeartRateService.instance.flush().catchError((Object _) {}),
    );
  }

  int get rangeDays => switch (rangeIndex) {
    0 => 1,
    1 => 7,
    _ => 30,
  };
  String get rangeName => switch (rangeIndex) {
    0 => 'Daily',
    1 => 'Weekly',
    _ => 'Monthly',
  };

  String keyFor(DateTime date) => DateFormat('yyyy-MM-dd').format(date);

  Stream<QuerySnapshot<Map<String, dynamic>>> _heartDataSnapshots() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      return Stream.error(StateError('Sign in to view heart-rate data.'));
    }
    final now = DateTime.now();
    return FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .where(
          FieldPath.documentId,
          isGreaterThanOrEqualTo: keyFor(
            now.subtract(const Duration(days: 59)),
          ),
        )
        .where(FieldPath.documentId, isLessThanOrEqualTo: keyFor(now))
        .orderBy(FieldPath.documentId)
        .snapshots();
  }

  List<_HeartDay> allDays(QuerySnapshot<Map<String, dynamic>>? snapshot) {
    return (snapshot?.docs ?? const []).map((doc) {
      final data = doc.data();
      final date = DateTime.parse(doc.id);
      final readings = mergedHeartRateHistory(data, fallbackDate: date)
          .map(
            (reading) =>
                _HeartReading(reading.bpm, reading.timestamp, reading.source),
          )
          .toList();
      final resting = ((data['resting_heart_rate'] as Map?)?['avg'] as num?)
          ?.toDouble();
      return _HeartDay(date, readings, resting, hrvReadings(data));
    }).toList();
  }

  List<_HeartDay> currentDays(List<_HeartDay> all) {
    final byKey = {for (final day in all) keyFor(day.date): day};
    final today = DateUtils.dateOnly(DateTime.now());
    return List.generate(rangeDays, (index) {
      final date = today.subtract(Duration(days: rangeDays - index - 1));
      return byKey[keyFor(date)] ?? _HeartDay(date, const [], null, const {});
    });
  }

  List<_HeartDay> previousDays(List<_HeartDay> all) {
    // The first day of the current range (exclusive end): the previous
    // period ends the day before it, with no gap.
    final end = DateUtils.dateOnly(
      DateTime.now(),
    ).subtract(Duration(days: rangeDays - 1));
    final start = end.subtract(Duration(days: rangeDays));
    return all
        .where((day) => !day.date.isBefore(start) && day.date.isBefore(end))
        .toList();
  }

  double? average(Iterable<double> values) {
    final list = values.toList();
    return list.isEmpty ? null : list.reduce((a, b) => a + b) / list.length;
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
          icon: const Icon(CupertinoIcons.back, color: purple),
        ),
        title: const Text(
          'Heart Rate',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _heartDataStream,
        builder: (context, snapshot) {
          // 6M and Y read the lifetime history instead; the stream stays
          // subscribed so going back to D/W/M is instant.
          if (rangeIndex > 2) {
            return MetricHistoryView(
              metric: HistoryMetric.heartRate,
              months: rangeIndex == 3 ? 6 : 12,
              header: rangeSelector(),
            );
          }
          if (!snapshot.hasData &&
              snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CupertinoActivityIndicator());
          }
          final all = allDays(snapshot.data);
          final uid = FirebaseAuth.instance.currentUser?.uid;
          if (uid == null) return const SizedBox.shrink();
          return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _userStream,
            builder: (context, userSnapshot) {
              final user = userSnapshot.data?.data();
              final hasConnectedWearable =
                  user?['whoopConnected'] == true ||
                  user?['fitbitConnected'] == true;
              final since = DateUtils.dateOnly(
                DateTime.now(),
              ).subtract(const Duration(days: 28));
              return content(
                currentDays(all),
                previousDays(all),
                usual: usualRange([
                  for (final day in all)
                    if (!day.date.isBefore(since)) ?day.resting,
                ]),
                hasConnectedWearable: hasConnectedWearable,
                restingNormal: restingNormal({
                  for (final day in all) day.date: ?day.resting,
                }, DateTime.now()),
              );
            },
          );
        },
      ),
    );
  }

  Widget content(
    List<_HeartDay> days,
    List<_HeartDay> previous, {
    required (double, double)? usual,
    required bool hasConnectedWearable,
    double? restingNormal,
  }) {
    final storedEntries = days.expand((day) => day.readings).toList();
    final hasWhoopHistoricalData = storedEntries.any(
      (reading) => reading.source == 'whoop_ble',
    );
    final storedReadings = storedEntries.map((entry) => entry.bpm).toList();
    final chartDays = days;
    final chartEntries = chartDays.expand((day) => day.readings).toList();
    final resting = days.map((day) => day.resting).whereType<double>().toList();
    final prior = previous
        .map((day) => day.resting)
        .whereType<double>()
        .toList();
    // Summary values and the graph use only the persisted screen snapshot.
    // Incoming Bluetooth packets update only the live wearable card below.
    final avg = average(storedReadings);
    final restingAvg = average(resting);
    final low = storedReadings.isEmpty
        ? null
        : storedReadings.reduce(math.min).round();
    final high = storedReadings.isEmpty
        ? null
        : storedReadings.reduce(math.max).round();
    // One HRV kind only: devices measure it differently (see hrvKinds).
    final hrvKind = hrvKinds
        .where((kind) => days.any((day) => day.hrv.containsKey(kind)))
        .firstOrNull;
    double? hrvAverage(List<_HeartDay> range) =>
        average(range.map((day) => day.hrv[hrvKind]).whereType<double>());
    final hrvAvg = hrvKind == null ? null : hrvAverage(days);
    final hrvPrior = hrvKind == null ? null : hrvAverage(previous);

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: ValueListenableBuilder<WhoopBleState>(
              valueListenable: WhoopBleHeartRateService.instance.state,
              builder: (context, bleState, _) {
                final hasWhoopData =
                    hasWhoopHistoricalData ||
                    (bleState.deviceName?.toUpperCase().contains('WHOOP') ??
                        false);
                return Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 7,
                  runSpacing: 4,
                  children: [
                    Text(
                      storedReadings.isEmpty
                          ? 'Not synced yet'
                          : 'Updated ${DateFormat('h:mm a').format(DateTime.now())}',
                      style: TextStyle(
                        color: context.vivordoColors.textSecondary,
                      ),
                    ),
                    if (hasWhoopData) ...[
                      Text(
                        '· Data includes',
                        style: TextStyle(
                          color: context.vivordoColors.textSecondary,
                        ),
                      ),
                      const WhoopSourceBadge(compact: true),
                    ],
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 18),
          rangeSelector(),
          const SizedBox(height: 18),
          // Hidden until the saved collapsed state loads, so it doesn't jump.
          if (WhoopBleHeartRateService.isSupported &&
              hasConnectedWearable &&
              _wearableCollapsed != null) ...[
            ValueListenableBuilder<WhoopBleState>(
              valueListenable: WhoopBleHeartRateService.instance.state,
              builder: (context, bleState, _) => wearableLiveCard(bleState),
            ),
            const SizedBox(height: 18),
          ],
          summary(avg, low, high),
          // W and M use the same card as 6M and Y, so the bars morph.
          if (rangeIndex == 0) ...[
            section('$rangeName trend'),
            chart(chartDays, chartEntries, restingAvg, usual),
          ] else ...[
            const SizedBox(height: 18),
            MetricChartCard(
              label: 'Average resting',
              number: restingAvg?.round().toString() ?? '–',
              unit: restingAvg == null ? '' : 'bpm',
              range: dayRangeText(chartDays.first.date),
              chart: restingBars(chartDays, usual),
              caption:
                  "Each bar is a day's resting heart rate."
                  '${usual == null ? '' : ' The band is your usual range over the last 28 days.'}'
                  ' The solid bar is your lowest day.',
            ),
            const SizedBox(height: 26),
            const Text(
              'By day',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            _byDay(chartDays, usual),
          ],
          section('Heart rate zones'),
          zones(storedReadings),
          if (hrvKind != null && hrvAvg != null) ...[
            section('Heart rate variability'),
            hrvCard(hrvKind, hrvAvg, hrvPrior),
          ],
          section('Insight'),
          insight(
            heartInsight(
              isDay: rangeIndex == 0,
              rangeDays: rangeDays,
              todayResting: days.last.resting,
              restingNormal: restingNormal,
              todayReadings: storedReadings,
              // Medians, so one off morning can't flip the comparison.
              rangeResting: median(resting),
              priorResting: median(prior),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pairWearable() async {
    final selected = await showAppleSheet<WhoopBleDevice>(
      context,
      builder: (_) => const _PairWearableSheet(),
    );
    if (selected == null) return;
    try {
      await WhoopBleHeartRateService.instance.pairAndStart(selected);
    } catch (error) {
      debugPrint('Could not pair wearable: $error');
      if (!mounted) return;
      // The service's StateErrors carry our own plain-language messages.
      showToast(
        context,
        error is StateError
            ? error.message
            : "Couldn't connect to your wearable. Try again.",
        kind: ToastKind.error,
      );
    }
  }

  void _toggleWearableCollapsed() {
    final collapsed = !(_wearableCollapsed ?? false);
    setState(() => _wearableCollapsed = _savedWearableCollapsed = collapsed);
    unawaited(
      _storage
          .write(key: _wearableCollapsedKey, value: '$collapsed')
          .catchError((Object _) {}),
    );
  }

  Future<void> _forgetWearable() =>
      WhoopBleHeartRateService.instance.stop(clearPairing: true);

  Widget wearableLiveCard(WhoopBleState bleState) {
    final busy =
        bleState.status == WhoopBleStatus.scanning ||
        bleState.status == WhoopBleStatus.connecting;
    final hasReading = bleState.isConnected && bleState.bpm != null;
    // Stop works while connecting too, so a band that isn't nearby can be
    // left alone instead of retried.
    final live = bleState.isPaired && (bleState.isConnected || busy);
    final collapsed = _wearableCollapsed ?? false;
    final statusLabel = switch (bleState.status) {
      WhoopBleStatus.unpaired => 'Not paired',
      WhoopBleStatus.scanning => 'Scanning',
      WhoopBleStatus.connecting => 'Connecting',
      WhoopBleStatus.connected when hasReading => 'Live',
      WhoopBleStatus.connected => 'Connected',
      WhoopBleStatus.disconnected => 'Paused',
      WhoopBleStatus.unavailable => 'Unavailable',
      WhoopBleStatus.error => 'Connection issue',
    };
    final statusColor = switch (bleState.status) {
      WhoopBleStatus.connected when hasReading => red,
      WhoopBleStatus.connected => context.vivordoColors.success,
      WhoopBleStatus.scanning || WhoopBleStatus.connecting => purple,
      WhoopBleStatus.unpaired ||
      WhoopBleStatus.disconnected => context.vivordoColors.textSecondary,
      WhoopBleStatus.unavailable ||
      WhoopBleStatus.error => context.vivordoColors.warning,
    };
    final String? detailText = switch (bleState.status) {
      WhoopBleStatus.unpaired =>
        'Pair your wearable to see your heart rate here in real time.',
      WhoopBleStatus.scanning => 'Looking for nearby heart-rate broadcasts…',
      WhoopBleStatus.connecting => 'Establishing a live connection…',
      WhoopBleStatus.connected when hasReading => null,
      WhoopBleStatus.connected => 'Waiting for the first heart-rate reading…',
      WhoopBleStatus.disconnected => 'Live monitoring is currently stopped.',
      WhoopBleStatus.unavailable || WhoopBleStatus.error =>
        bleState.message ?? 'Wearable Bluetooth is unavailable.',
    };
    return card(
      padding: EdgeInsets.fromLTRB(20, 18, 20, collapsed ? 18 : 16),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 200),
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              button: true,
              expanded: !collapsed,
              label: 'Live wearable heart rate',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggleWearableCollapsed,
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: purple.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        CupertinoIcons.bluetooth,
                        color: purple,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Live wearable heart rate',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: .12),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasReading) ...[
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: statusColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            statusLabel,
                            style: TextStyle(
                              color: statusColor,
                              fontSize: 13,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: collapsed ? 0 : .5,
                      duration: const Duration(milliseconds: 200),
                      child: Icon(
                        CupertinoIcons.chevron_down,
                        color: context.vivordoColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!collapsed) ...[
              const SizedBox(height: 20),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: hasReading
                    ? Row(
                        key: ValueKey(bleState.bpm),
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(bottom: 7),
                            child: Icon(
                              CupertinoIcons.heart_fill,
                              color: red,
                              size: 28,
                            ),
                          ),
                          const SizedBox(width: 11),
                          Text(
                            '${bleState.bpm}',
                            style: const TextStyle(
                              color: red,
                              fontSize: 58,
                              height: .9,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -2,
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.only(left: 7, bottom: 5),
                            child: Text(
                              'bpm',
                              style: TextStyle(
                                color: red,
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Row(
                        key: ValueKey(bleState.status),
                        children: [
                          if (busy)
                            const SizedBox(
                              width: 28,
                              height: 28,
                              child: CupertinoActivityIndicator(radius: 14),
                            )
                          else
                            Icon(
                              CupertinoIcons.waveform_path_ecg,
                              color: statusColor,
                              size: 36,
                            ),
                          const SizedBox(width: 12),
                          Text(
                            bleState.isConnected ? '-- bpm' : 'Live heart rate',
                            style: TextStyle(
                              color: context.vivordoColors.textPrimary,
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
              ),
              if (detailText != null) ...[
                const SizedBox(height: 10),
                Text(
                  detailText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.vivordoColors.textSecondary,
                    fontSize: 15,
                  ),
                ),
              ],
              if (bleState.deviceName != null) ...[
                const SizedBox(height: 5),
                Text(
                  bleState.deviceName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.vivordoColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Divider(height: 1, color: context.vivordoColors.border),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: !bleState.isPaired
                          ? (busy ? null : _pairWearable)
                          : live
                          ? WhoopBleHeartRateService.instance.pause
                          : WhoopBleHeartRateService.instance.resume,
                      style: FilledButton.styleFrom(
                        backgroundColor: live
                            ? context.vivordoColors.cardMuted
                            : purple,
                        foregroundColor: live
                            ? context.vivordoColors.textPrimary
                            : Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: Icon(
                        live
                            ? CupertinoIcons.stop_fill
                            : CupertinoIcons.play_fill,
                        size: 19,
                      ),
                      label: Text(
                        live
                            ? 'Stop live'
                            : bleState.isPaired
                            ? 'Start live'
                            : 'Pair wearable',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  if (bleState.isPaired) ...[
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: busy ? null : _forgetWearable,
                      child: Text(
                        'Forget',
                        style: TextStyle(
                          color: context.vivordoColors.textSecondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget section(String title) => Padding(
    padding: const EdgeInsets.only(top: 26, bottom: 10),
    child: Text(
      title,
      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
    ),
  );

  Widget rangeSelector() => AppSegmented<int>(
    segments: const {0: 'D', 1: 'W', 2: 'M', 3: '6M', 4: 'Y'},
    value: rangeIndex,
    onChanged: (index) => setState(() {
      rangeIndex = index;
      _day = null;
    }),
  );

  Widget summary(double? avg, int? low, int? high) => card(
    padding: const EdgeInsets.all(20),
    child: Row(
      children: [
        stat('Low', low?.toString() ?? '--', unit: 'bpm'),
        divider(),
        stat('Average', avg?.round().toString() ?? '--', unit: 'bpm'),
        divider(),
        stat('High', high?.toString() ?? '--', unit: 'bpm'),
      ],
    ),
  );

  Widget stat(String label, String value, {String? unit}) => Expanded(
    child: Column(
      children: [
        Text(
          label,
          style: TextStyle(color: context.vivordoColors.textSecondary),
        ),
        const SizedBox(height: 5),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: value,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (unit != null && value != '--')
                TextSpan(
                  text: ' $unit',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          maxLines: 1,
          textAlign: TextAlign.center,
        ),
      ],
    ),
  );

  Widget divider() =>
      Container(width: 1, height: 44, color: context.vivordoColors.border);

  /// The day picked in the chart or in "By day" (an index into the range's
  /// days); both show the same one.
  int? _day;

  void _pick(int? day) => setState(() => _day = day);

  /// Each day's resting heart rate against the usual band. The line starts
  /// just under the lowest day, as the chart does.
  Widget _byDay(List<_HeartDay> days, (double, double)? usual) {
    final resting = [for (final day in days) ?day.resting];
    final low = resting.isEmpty ? 0.0 : resting.reduce(math.min) - 5;
    final high = resting.isEmpty ? 1.0 : resting.reduce(math.max) + 3;
    return MetricDayBreakdown(
      month: rangeIndex == 2,
      color: HistoryMetric.heartRate.color,
      mark: usual == null ? null : (usual.$1 + usual.$2) / 2,
      scaleMin: low,
      scaleMax: high,
      compact: HistoryMetric.heartRate.compact,
      selected: _day,
      onSelected: _pick,
      days: [
        for (final day in days)
          (
            date: day.date,
            value: day.resting ?? 0,
            text: day.resting == null
                ? 'No reading'
                : '${day.resting!.round()} bpm',
            note: day.resting == null || usual == null
                ? ''
                : day.resting! > usual.$2
                ? 'Above usual'
                : day.resting! < usual.$1
                ? 'Below usual'
                : 'About usual',
            met: false,
            hours: null,
          ),
      ],
    );
  }

  /// W and M: a bar per day's resting heart rate, like the 6M and Y views.
  Widget restingBars(List<_HeartDay> days, (double, double)? usual) {
    final values = [for (final day in days) day.resting ?? 0];
    final best = bestBar(values, lowest: true);
    return MetricBarChart(
      selected: _day,
      onSelected: _pick,
      values: values,
      labels: dayBarLabels([for (final day in days) day.date]),
      tooltips: [
        for (final day in days)
          '${DateFormat('EEE, MMM d').format(day.date)}\n'
              '${day.resting?.round() ?? '--'} bpm resting',
      ],
      best: best,
      usual: usual,
      fromLowest: true,
      color: HistoryMetric.heartRate.color,
      summary: best == null
          ? 'Last ${days.length} days: no resting heart rate.'
          : 'Resting heart rate for the last ${days.length} days. Lowest '
                'on ${DateFormat('EEEE, MMMM d').format(days[best].date)} '
                'at ${days[best].resting!.round()} bpm.',
    );
  }

  Widget chart(
    List<_HeartDay> days,
    List<_HeartReading> entries,
    double? resting,
    (double, double)? usual,
  ) {
    final isDay = rangeIndex == 0;
    if (!isDay) return restingBars(days, usual);
    final scoredDays = isDay
        ? const <_HeartDay>[]
        : days.where((day) => day.resting != null).toList();
    final buckets = isDay
        ? _bucketDayReadings(entries)
        : const <_HeartBucket>[];
    final values = isDay
        ? buckets.map((bucket) => bucket.average).toList()
        : scoredDays.map((day) => day.resting!).toList();
    final dates = isDay
        ? buckets.map((bucket) => bucket.timestamp).toList()
        : scoredDays.map((day) => day.date).toList();
    final lows = isDay
        ? buckets.map((bucket) => bucket.low).toList()
        : const <double>[];
    final highs = isDay
        ? buckets.map((bucket) => bucket.high).toList()
        : const <double>[];
    final labels = isDay
        ? dates.map((date) => DateFormat('h:mm a').format(date)).toList()
        : scoredDays
              .map(
                (day) => rangeIndex == 2
                    ? DateFormat('M/d').format(day.date)
                    : DateFormat('E').format(day.date),
              )
              .toList();
    return card(
      padding: const EdgeInsets.fromLTRB(10, 18, 10, 8),
      child: SizedBox(
        height: 245,
        child: _HeartChart(
          values: values,
          labels: labels,
          dates: dates,
          lows: lows,
          highs: highs,
          resting: isDay ? resting : null,
          showTime: isDay,
        ),
      ),
    );
  }

  List<_HeartBucket> _bucketDayReadings(List<_HeartReading> entries) {
    const bucketSize = Duration(minutes: 1);
    final bucketMilliseconds = bucketSize.inMilliseconds;
    final grouped = <int, List<_HeartReading>>{};
    for (final entry in entries) {
      final bucket =
          entry.timestamp.millisecondsSinceEpoch ~/ bucketMilliseconds;
      grouped.putIfAbsent(bucket, () => []).add(entry);
    }

    final keys = grouped.keys.toList()..sort();
    return keys.map((key) {
      final readings = grouped[key]!;
      final values = readings.map((reading) => reading.bpm).toList();
      return _HeartBucket(
        average(readings.map((reading) => reading.bpm))!,
        values.reduce(math.min),
        values.reduce(math.max),
        readings.first.timestamp,
      );
    }).toList();
  }

  Widget zones(List<double> readings) {
    final counts = {for (final zone in HeartRateZone.values) zone: 0};
    for (final reading in readings) {
      final category = heartRateZoneFor(reading);
      counts[category] = counts[category]! + 1;
    }
    final total = math.max(1, readings.length);
    return card(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(
        children: [
          for (var index = 0; index < HeartRateZone.values.length; index++) ...[
            if (index > 0)
              Divider(height: 1, color: context.vivordoColors.border),
            zone(
              HeartRateZone.values[index].label,
              HeartRateZone.values[index].rangeLabel,
              counts[HeartRateZone.values[index]]!,
              total,
            ),
          ],
        ],
      ),
    );
  }

  Widget zone(String title, String range, int count, int total) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 13),
    child: Row(
      children: [
        SizedBox(
          width: 105,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 16)),
              Text(
                range,
                style: TextStyle(color: context.vivordoColors.textSecondary),
              ),
            ],
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: count / total,
              minHeight: 9,
              color: red.withValues(alpha: .7),
              backgroundColor: context.vivordoColors.cardMuted,
            ),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 62,
          child: Text(
            '$count reading${count == 1 ? '' : 's'}',
            textAlign: TextAlign.end,
            style: const TextStyle(fontSize: 11),
          ),
        ),
      ],
    ),
  );

  Widget hrvCard(String kind, double avg, double? prior) {
    final device = switch (kind) {
      'rmssd:whoop' => 'WHOOP',
      'rmssd:fitbit' => 'Fitbit',
      _ => 'Apple Watch',
    };
    final when = kind == 'sdnn' ? 'daytime readings' : 'overnight';
    final change = prior == null ? null : (avg - prior).round();
    final period = switch (rangeIndex) {
      0 => 'yesterday',
      1 => 'the previous week',
      _ => 'the previous month',
    };
    final comparison = change == null
        ? null
        : change == 0
        ? 'Same as $period'
        : '${change.abs()} ms ${change > 0 ? 'higher' : 'lower'} than $period';
    return card(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          bubble(CupertinoIcons.graph_square, const Color(0xFF20B26B)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: avg.round().toString(),
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const TextSpan(
                        text: ' ms',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$device · $when${comparison == null ? '' : ' · $comparison'}',
                  style: TextStyle(color: context.vivordoColors.textSecondary),
                ),
                const SizedBox(height: 6),
                Text(
                  'Devices measure HRV differently, so Vivordo only compares '
                  'this with your other $device readings.',
                  style: TextStyle(
                    color: context.vivordoColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget insight(DetailInsight insight) {
    final (icon, color) = insightStyle(insight.tone);
    return card(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          bubble(icon, color),
          const SizedBox(width: 14),
          Expanded(
            child: Text(insight.text, style: const TextStyle(fontSize: 16)),
          ),
        ],
      ),
    );
  }

  Widget card({required Widget child, required EdgeInsets padding}) =>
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

  Widget bubble(IconData icon, Color color) => Container(
    width: 54,
    height: 54,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .1),
      shape: BoxShape.circle,
    ),
    child: Icon(icon, color: color, size: 29),
  );
}

class _HeartDay {
  const _HeartDay(this.date, this.readings, this.resting, this.hrv);
  final DateTime date;
  final List<_HeartReading> readings;
  final double? resting;
  final Map<String, double> hrv; // keyed by kind, see hrvReadings
}

class _HeartReading {
  const _HeartReading(this.bpm, this.timestamp, this.source);
  final double bpm;
  final DateTime timestamp;
  final String? source;
}

class _HeartBucket {
  const _HeartBucket(this.average, this.low, this.high, this.timestamp);
  final double average;
  final double low;
  final double high;
  final DateTime timestamp;
}

class _HeartChart extends StatefulWidget {
  const _HeartChart({
    required this.values,
    required this.labels,
    required this.dates,
    required this.lows,
    required this.highs,
    required this.resting,
    required this.showTime,
  });
  final List<double> values;
  final List<String> labels;
  final List<DateTime> dates;
  final List<double> lows;
  final List<double> highs;
  final double? resting;
  final bool showTime;

  @override
  State<_HeartChart> createState() => _HeartChartState();
}

class _HeartChartState extends State<_HeartChart> {
  int? selected;

  void select(double x, double width) {
    if (widget.values.isEmpty) return;
    final left = widget.showTime ? 8.0 : 38.0;
    final right = widget.showTime ? 40.0 : 0.0;
    var index = 0;
    if (widget.values.length > 1) {
      final chartWidth = width - left - right;
      index = (((x - left) / chartWidth) * (widget.values.length - 1))
          .round()
          .clamp(0, widget.values.length - 1);
    }
    if (selected == index) return;
    HapticFeedback.selectionClick();
    setState(() => selected = index);
  }

  @override
  void didUpdateWidget(covariant _HeartChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(widget.values, oldWidget.values) ||
        !listEquals(widget.dates, oldWidget.dates)) {
      selected = null;
    }
  }

  /// What the chart shows, for VoiceOver: the average, the low and the high.
  /// A day has a low and high per bucket; a range has one resting value a day.
  String get _summary {
    final v = widget.values;
    if (v.isEmpty) return 'Heart rate: no readings.';
    final lows = widget.showTime ? widget.lows : v;
    final highs = widget.showTime ? widget.highs : v;
    final average = v.reduce((a, b) => a + b) / v.length;
    var low = 0, high = 0;
    for (var i = 1; i < v.length; i++) {
      if (lows[i] < lows[low]) low = i;
      if (highs[i] > highs[high]) high = i;
    }
    final when = widget.showTime
        ? DateFormat('h:mm a')
        : DateFormat(v.length <= 7 ? 'EEEE' : 'MMM d');
    final at = widget.showTime ? 'at' : 'on';
    return '${widget.showTime ? 'Heart rate today' : 'Resting heart rate, last ${v.length} days'}: '
        'average ${average.round()} bpm, '
        'lowest ${lows[low].round()} $at ${when.format(widget.dates[low])}, '
        'highest ${highs[high].round()} $at ${when.format(widget.dates[high])}'
        '${widget.resting == null ? '' : ', resting ${widget.resting!.round()}'}.';
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: _summary,
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (event) =>
              select(event.localPosition.dx, constraints.maxWidth),
          onHorizontalDragUpdate: (event) =>
              select(event.localPosition.dx, constraints.maxWidth),
          child: CustomPaint(
            size: Size.infinite,
            painter: _HeartChartPainter(
              values: widget.values,
              labels: widget.labels,
              dates: widget.dates,
              lows: widget.lows,
              highs: widget.highs,
              resting: widget.resting,
              showTime: widget.showTime,
              selected: selected,
              dark: Theme.of(context).brightness == Brightness.dark,
            ),
          ),
        ),
      ),
    ),
  );
}

class _HeartChartPainter extends CustomPainter {
  const _HeartChartPainter({
    required this.values,
    required this.labels,
    required this.dates,
    required this.lows,
    required this.highs,
    required this.resting,
    required this.showTime,
    required this.selected,
    required this.dark,
  });
  final List<double> values;
  final List<String> labels;
  final List<DateTime> dates;
  final List<double> lows;
  final List<double> highs;
  final double? resting;
  final bool showTime;
  final int? selected;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final left = showTime ? 8.0 : 38.0;
    final right = showTime ? 40.0 : 0.0;
    final bottom = showTime ? 38.0 : 28.0;
    final height = size.height - bottom;
    final width = size.width - left - right;
    final rightEdge = left + width;
    var minimum = 0.0;
    var maximum = 120.0;
    final hasRanges =
        lows.length == values.length &&
        highs.length == values.length &&
        values.isNotEmpty;
    if (values.isNotEmpty) {
      final rawMinimum = hasRanges
          ? lows.reduce(math.min)
          : values.reduce(math.min);
      final rawMaximum = hasRanges
          ? highs.reduce(math.max)
          : values.reduce(math.max);
      minimum = math.max(30.0, ((rawMinimum - 5) / 10).floor() * 10.0);
      maximum = math.min(220.0, ((rawMaximum + 5) / 10).ceil() * 10.0);
      if (maximum - minimum < 30) {
        final padding = (30 - (maximum - minimum)) / 2;
        minimum = math.max(30.0, minimum - padding);
        maximum = math.min(220.0, maximum + padding);
      }
    }
    final valueRange = math.max(1.0, maximum - minimum);
    double yFor(double value) =>
        height * (1 - ((value - minimum) / valueRange).clamp(0.0, 1.0));

    final grid = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: .08)
      ..strokeWidth = 1;
    final gridDivisions = showTime ? 2 : 3;
    for (var i = 0; i <= gridDivisions; i++) {
      final y = height * i / gridDivisions;
      canvas.drawLine(Offset(left, y), Offset(rightEdge, y), grid);
      final labelValue = maximum - valueRange * i / gridDivisions;
      text(
        canvas,
        '${labelValue.round()}',
        Offset(showTime ? rightEdge + 6 : 0, math.max(0, y - 6)),
        10,
      );
    }
    if (values.isEmpty) return;

    final points = List.generate(values.length, (i) {
      final x = values.length == 1
          ? left + width / 2
          : left + width * i / (values.length - 1);
      return Offset(x, yFor(values[i]));
    });

    if (resting != null && resting! >= minimum && resting! <= maximum) {
      final y = yFor(resting!);
      canvas.drawLine(
        Offset(left, y),
        Offset(rightEdge, y),
        Paint()
          ..color = Colors.grey
          ..strokeWidth = 1.2,
      );
    }

    if (showTime) {
      _drawDayLine(canvas, points);
    } else if (points.length == 1) {
      canvas.drawCircle(
        points.first,
        5,
        Paint()..color = const Color(0xFFFF3B4E),
      );
    } else {
      final path = smoothChartPath(points);
      final fill = Path.from(path)
        ..lineTo(points.last.dx, height)
        ..lineTo(points.first.dx, height)
        ..close();
      canvas.drawPath(
        fill,
        Paint()
          ..shader = ui.Gradient.linear(Offset.zero, Offset(0, height), [
            const Color(0xFFFF3B4E).withValues(alpha: .2),
            const Color(0xFFFF3B4E).withValues(alpha: 0),
          ]),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFFFF3B4E)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    if (showTime) {
      final tickPaint = Paint()
        ..color = (dark ? Colors.white : Colors.black).withValues(alpha: .16)
        ..strokeWidth = 1;
      final tickCount = math.min(size.width < 330 ? 3 : 4, points.length);
      for (var i = 0; i < tickCount; i++) {
        final index = tickCount == 1
            ? 0
            : (i * (points.length - 1) / (tickCount - 1)).round();
        final tickX = points[index].dx;
        canvas.drawLine(
          Offset(tickX, height),
          Offset(tickX, height + 5),
          tickPaint,
        );
        final tickDate = dates[index];
        centerTextClamped(
          canvas,
          '${DateFormat('h:mm').format(tickDate)}\n'
          '${DateFormat('a').format(tickDate)}',
          tickX,
          height + 7,
          9,
          left,
          rightEdge,
        );
      }
    } else {
      for (var i = 0; i < points.length; i++) {
        if (values.length <= 10 || i % 5 == 0 || i == values.length - 1) {
          centerText(canvas, labels[i], Offset(points[i].dx, height + 7), 9);
        }
      }
    }

    final index = selected;
    if (index != null && index < points.length) {
      final point = points[index];
      canvas.drawLine(
        Offset(point.dx, 0),
        Offset(point.dx, height),
        Paint()
          ..color = (dark ? Colors.white : Colors.black).withValues(alpha: .1)
          ..strokeWidth = 1,
      );
      final label = showTime
          ? '${values[index].round()} bpm\n'
                '${DateFormat('h:mm a').format(dates[index])}'
          : '${DateFormat('MMM d').format(dates[index])}\n'
                '${values[index].round()} bpm';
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
      final x = (point.dx - boxWidth / 2).clamp(left, rightEdge - boxWidth);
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

  void _drawDayLine(Canvas canvas, List<Offset> points) {
    const elevatedThreshold = 100.0;
    final normalPaint = Paint()
      ..color = const Color(0xFF69AEB2)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final elevatedPaint = Paint()
      ..color = const Color(0xFFFFC43A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    if (points.length == 1) {
      final paint = values.first >= elevatedThreshold
          ? elevatedPaint
          : normalPaint;
      canvas.drawLine(
        Offset(points.first.dx - 4, points.first.dy),
        Offset(points.first.dx + 4, points.first.dy),
        paint,
      );
      return;
    }

    for (var i = 1; i < points.length; i++) {
      if (dates[i].difference(dates[i - 1]).abs() >
          const Duration(minutes: 30)) {
        continue;
      }

      final previousValue = values[i - 1];
      final currentValue = values[i];
      final previousElevated = previousValue >= elevatedThreshold;
      final currentElevated = currentValue >= elevatedThreshold;
      if (previousElevated == currentElevated) {
        canvas.drawLine(
          points[i - 1],
          points[i],
          currentElevated ? elevatedPaint : normalPaint,
        );
        continue;
      }

      final crossingFraction =
          (elevatedThreshold - previousValue) / (currentValue - previousValue);
      final crossing = Offset.lerp(
        points[i - 1],
        points[i],
        crossingFraction.clamp(0.0, 1.0),
      )!;
      canvas.drawLine(
        points[i - 1],
        crossing,
        previousElevated ? elevatedPaint : normalPaint,
      );
      canvas.drawLine(
        crossing,
        points[i],
        currentElevated ? elevatedPaint : normalPaint,
      );
    }
  }

  void text(Canvas canvas, String value, Offset offset, double size) {
    final painter = TextPainter(
      textScaler: chartTextScaler,
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontSize: size,
          color: dark ? Colors.white54 : Colors.black45,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: ui.TextDirection.ltr,
    )..layout();
    painter.paint(canvas, offset);
  }

  void centerText(Canvas canvas, String value, Offset offset, double size) {
    final painter = TextPainter(
      textScaler: chartTextScaler,
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontSize: size,
          color: dark ? Colors.white54 : Colors.black45,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: ui.TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset(offset.dx - painter.width / 2, offset.dy));
  }

  void centerTextClamped(
    Canvas canvas,
    String value,
    double x,
    double y,
    double size,
    double minimumX,
    double maximumX,
  ) {
    final painter = TextPainter(
      textScaler: chartTextScaler,
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontSize: size,
          color: dark ? Colors.white54 : Colors.black45,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: ui.TextDirection.ltr,
    )..layout();
    final left = (x - painter.width / 2).clamp(
      minimumX,
      maximumX - painter.width,
    );
    painter.paint(canvas, Offset(left, y));
  }

  @override
  bool shouldRepaint(covariant _HeartChartPainter oldDelegate) =>
      !listEquals(values, oldDelegate.values) ||
      !listEquals(labels, oldDelegate.labels) ||
      !listEquals(dates, oldDelegate.dates) ||
      !listEquals(lows, oldDelegate.lows) ||
      !listEquals(highs, oldDelegate.highs) ||
      selected != oldDelegate.selected ||
      resting != oldDelegate.resting ||
      showTime != oldDelegate.showTime ||
      dark != oldDelegate.dark;
}

/// Opens straight away and lists nearby heart-rate broadcasts as the scan
/// finds them, with how to turn sharing on; closes with the one tapped.
class _PairWearableSheet extends StatefulWidget {
  const _PairWearableSheet();

  @override
  State<_PairWearableSheet> createState() => _PairWearableSheetState();
}

class _PairWearableSheetState extends State<_PairWearableSheet> {
  final _ble = WhoopBleHeartRateService.instance;
  List<WhoopBleDevice> _devices = const [];
  bool _scanning = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    _ble.stopScan();
    super.dispose();
  }

  Future<void> _scan() async {
    try {
      final devices = await _ble.scanForDevices(
        onFound: (devices) {
          if (mounted) setState(() => _devices = devices);
        },
      );
      if (mounted) setState(() => _devices = devices);
    } catch (error) {
      debugPrint('Wearable scan failed: $error');
      // The service's StateErrors carry our own plain-language messages.
      if (mounted) {
        setState(
          () => _error = error is StateError
              ? error.message
              : "Couldn't search for wearables. Try again.",
        );
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  void _searchAgain() {
    setState(() {
      _scanning = true;
      _error = null;
      _devices = const [];
    });
    _scan();
  }

  static String _signalLabel(int rssi) => rssi >= -60
      ? 'Strong signal'
      : rssi >= -75
      ? 'Fair signal'
      : 'Weak signal';

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    Widget howTo(String name, String steps) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            name,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            steps,
            style: TextStyle(
              fontSize: 15,
              height: 1.3,
              color: colors.textSecondary,
            ),
          ),
        ],
      ),
    );
    return AppleFormSheet(
      title: 'Pair a wearable',
      doneLabel: 'Search again',
      onDone: _scanning ? null : _searchAgain,
      children: [
        AppleFormGroup(
          header: 'Nearby',
          footer:
              _error ??
              (!_scanning && _devices.isEmpty
                  ? 'Turn on heart-rate sharing, keep the wearable close to '
                        'your phone, then search again.'
                  : null),
          children: [
            for (final device in _devices)
              AppleFormRow(
                label: device.name,
                value: _signalLabel(device.rssi),
                chevron: true,
                onTap: () {
                  _ble.stopScan();
                  Navigator.pop(context, device);
                },
              ),
            if (_scanning)
              const AppleFormRow(
                label: 'Looking for wearables…',
                trailing: CupertinoActivityIndicator(),
              )
            else if (_devices.isEmpty)
              const AppleFormRow(label: 'None found'),
          ],
        ),
        AppleFormGroup(
          header: 'Turn on heart-rate sharing first',
          children: [
            howTo('WHOOP', 'In the WHOOP app, turn on Heart Rate Broadcast.'),
            howTo(
              'Fitbit',
              'In the Google Health app, open Connections → Fitbit Air and tap Share heart rate.',
            ),
            howTo(
              'Chest straps and others',
              'Most start sharing as soon as you put them on.',
            ),
          ],
        ),
      ],
    );
  }
}
