import 'dart:async';
import '../src/services/metrics_repository.dart';
import '../src/utils/sleep_nights.dart' show patternNights, sleepRatings;
import '../widgets/duo_layout.dart';
import '../widgets/visible_stream_builder.dart';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:provider/provider.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:vivordo_health/src/services/achievement_inputs.dart';
import 'package:vivordo_health/src/services/achievement_service.dart';
import 'package:vivordo_health/src/services/health_service.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import 'package:vivordo_health/src/utils/heart_rate_history.dart';
import 'package:vivordo_health/src/utils/hrv.dart' show hrvVersus;
import 'package:vivordo_health/src/utils/home_metrics_summary.dart'
    show durationUntilNextLocalDay;
import 'profile_screen.dart';
import 'heart_rate_detail_screen.dart';
import 'hrv_detail_screen.dart';
import 'vo2_max_detail_screen.dart';
import 'active_calories_detail_screen.dart';
import 'exercise_detail_screen.dart';
import 'mood_detail_screen.dart';
import 'sleep_detail_screen.dart';
import 'steps_detail_screen.dart';
import 'metric_history_screen.dart' show HistoryMetric;
import 'physical_health_screen.dart';
import '../widgets/daily_tags.dart' show tagLastNightSick;
import '../src/utils/metrics_insights.dart';
import '../src/utils/physical_health_view.dart';
import '../widgets/building_ring_centre.dart';
import '../widgets/card_carry.dart';
import 'package:vivordo_health/widgets/apple_ui.dart';
import 'package:vivordo_health/widgets/whoop_source_badge.dart';
import '../src/utils/chart_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// DashboardScreen
//
// Uses ONE combined Firestore listener for all metrics (instead of 9 separate
// ones) to avoid Firestore's internal watch-stream assertion errors that occur
// when too many concurrent listeners are open at the same time.
//
// Consent is a second listener on the users/ doc (already open app-wide).
// Total listeners: 2 instead of the previous ~13.
// ─────────────────────────────────────────────────────────────────────────────

class DashboardScreen extends StatefulWidget {
  final VoidCallback? onScanTap;
  final bool isActive;

  /// Spotlight targets for the Metrics tour.
  final Key? customizeKey;
  final Key? physicalHealthKey;
  final Key? keyMetricsKey;
  final Key? insightsKey;
  const DashboardScreen({
    super.key,
    this.onScanTap,
    this.isActive = true,
    this.customizeKey,
    this.physicalHealthKey,
    this.keyMetricsKey,
    this.insightsKey,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  // 5 weeks: Physical Health compares with 4 weeks ago, and the insights
  // compare this week with the 4 before it.
  final _scoresStream = scoresDailyStream(35);
  // The latest scores, for a listener that joins the broadcast stream late.
  Map<String, Map<String, dynamic>>? _scores;
  // Sleep for the insights' sleep pattern: Home's window, so its listeners
  // are shared rather than repeated.
  final _sleepWindow = switch (FirebaseAuth.instance.currentUser?.uid) {
    final uid? => MetricsRepository.instance.watchHomeHistory(
      uid: uid,
      now: DateTime.now(),
    ),
    null => const Stream<MetricWindow>.empty(),
  };
  static const Color accentPurple = VivordoTheme.brand;
  static const Color greenColor = Color(0xFF34C759);
  static const Color textGrey = Color(0xFF8E8E93);
  static const List<String> _defaultMetricOrder = [
    'mood',
    'steps',
    'active_calories',
    'exercise_time',
    'heart_rate_scan',
    'sleep',
    'hrv',
    'vo2max',
  ];

  // Today only: the Day / Week / Month filter is no longer shown.
  static const _daysBack = 1;

  // ── ONE combined stream for all metrics_daily docs in the date window ──────
  late Stream<QuerySnapshot<Map<String, dynamic>>> _allMetricsStream;
  bool _refreshingHealthMetrics = false;
  bool _automaticRefreshRequested = false;
  bool _automaticRefreshScheduled = false;
  Timer? _automaticRefreshTimer;
  DateTime? _lastManualHealthRefresh;
  static const List<String> _defaultKeyMetrics = [
    'mood',
    'steps',
    'active_calories',
    'exercise_time',
    'heart_rate_scan',
    'sleep',
    'hrv',
    'vo2max',
  ];
  // Added after people could first save their choice of tiles.
  static const _newKeyMetrics = {'hrv', 'vo2max'};
  Set<String> _enabledKeyMetrics = {..._defaultKeyMetrics};
  List<String> _keyMetricOrder = [..._defaultMetricOrder];
  bool _isLoadingMetricOrder = true;

  @override
  void initState() {
    super.initState();
    // The tiles read today only; the usual comes from the compact history
    // the achievements already hold, so this adds no reads.
    AchievementService.activityHistory().then((days) {
      if (mounted) setState(() => _history = days);
    }, onError: (Object _) {});
    _rebuildStreams();
    _loadMetricOrder();
    _requestAutomaticRefreshIfActive();
  }

  @override
  void didUpdateWidget(covariant DashboardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive && !widget.isActive) {
      _automaticRefreshTimer?.cancel();
      _automaticRefreshTimer = null;
      _automaticRefreshScheduled = false;
    }
    if (!oldWidget.isActive && widget.isActive) {
      if (_streamDay != localDayKey(DateTime.now())) _rebuildStreams();
      _requestAutomaticRefreshIfActive();
    }
  }

  void _requestAutomaticRefreshIfActive() {
    if (!widget.isActive ||
        _automaticRefreshRequested ||
        _automaticRefreshScheduled) {
      return;
    }
    _automaticRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive) {
        _automaticRefreshScheduled = false;
        return;
      }
      _automaticRefreshTimer = Timer(const Duration(milliseconds: 220), () {
        _automaticRefreshTimer = null;
        _automaticRefreshScheduled = false;
        if (!mounted || !widget.isActive || _automaticRefreshRequested) return;
        _automaticRefreshRequested = true;
        _refreshHealthMetricsFromHealth();
      });
    });
  }

  @override
  void dispose() {
    _automaticRefreshTimer?.cancel();
    _dayRolloverTimer?.cancel();
    _carried.dispose();
    super.dispose();
  }

  Future<void> _loadMetricOrder() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      if (mounted) setState(() => _isLoadingMetricOrder = false);
      return;
    }

    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .get();
      final preferences = snapshot.data()?['preferences'] as Map?;
      final savedKeyMetrics = preferences?['dashboardKeyMetrics'] as List?;
      final savedOrder = preferences?['dashboardKeyMetricOrder'] as List?;
      if (mounted) {
        setState(() {
          if (savedKeyMetrics != null) {
            _enabledKeyMetrics = savedKeyMetrics
                .whereType<String>()
                .map((metric) => metric == 'wellness' ? 'stress' : metric)
                .where(_defaultMetricOrder.contains)
                .toSet();
          }
          // Metrics added since the choice was saved start switched on.
          final known = {
            ...?savedOrder?.whereType<String>(),
            ...?savedKeyMetrics?.whereType<String>(),
          };
          if (savedKeyMetrics != null) {
            _enabledKeyMetrics.addAll(
              _newKeyMetrics.where((metric) => !known.contains(metric)),
            );
          }
          final validOrder =
              savedOrder
                  ?.whereType<String>()
                  .where(_defaultMetricOrder.contains)
                  .toList() ??
              savedKeyMetrics
                  ?.whereType<String>()
                  .where(_defaultMetricOrder.contains)
                  .toList() ??
              const <String>[];
          _keyMetricOrder = [
            ...validOrder,
            ..._defaultMetricOrder.where(
              (metric) => !validOrder.contains(metric),
            ),
          ];
        });
      }
    } catch (e) {
      debugPrint('DashboardScreen: failed to load metric order: $e');
    } finally {
      if (mounted) setState(() => _isLoadingMetricOrder = false);
    }
  }

  Future<void> _saveKeyMetrics(Set<String> metrics, List<String> order) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final ordered = order.where(metrics.contains).toList(growable: false);
    await FirebaseFirestore.instance.collection('users').doc(uid).set({
      'preferences': {
        'dashboardKeyMetrics': ordered,
        'dashboardKeyMetricOrder': order,
      },
    }, SetOptions(merge: true));
  }

  /// The local day the query was built for; it moves at midnight (a timer
  /// that also fires late, on resume) or when the tab is shown again.
  String _streamDay = '';
  Timer? _dayRolloverTimer;

  void _rebuildStreams() {
    _streamDay = localDayKey(DateTime.now());
    _allMetricsStream = _buildCombinedStream();
    _dayRolloverTimer?.cancel();
    _dayRolloverTimer = Timer(durationUntilNextLocalDay(DateTime.now()), () {
      if (mounted) setState(_rebuildStreams);
    });
  }

  Future<void> _refreshHealthMetricsFromHealth({
    bool showFeedback = false,
  }) async {
    if (_refreshingHealthMetrics) return;
    if (mounted) setState(() => _refreshingHealthMetrics = true);

    try {
      await HealthService().syncToFirestore(daysBack: _daysBack);
      if (!mounted) return;
      setState(() => _lastManualHealthRefresh = DateTime.now());
      if (showFeedback) {
        showToast(context, 'Metrics refreshed.', kind: ToastKind.success);
      }
    } catch (e) {
      debugPrint(
        'DashboardScreen: failed to refresh metrics from Apple Health: $e',
      );
      if (showFeedback && mounted) {
        showToast(
          context,
          "Couldn't refresh metrics. Try again.",
          kind: ToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _refreshingHealthMetrics = false);
    }
  }

  String _manualRefreshLabel() {
    final refreshed = _lastManualHealthRefresh;
    if (refreshed == null) return 'Refresh';
    final hour = refreshed.hour % 12 == 0 ? 12 : refreshed.hour % 12;
    final minute = refreshed.minute.toString().padLeft(2, '0');
    final suffix = refreshed.hour >= 12 ? 'PM' : 'AM';
    return 'Updated $hour:$minute $suffix';
  }

  /// Single Firestore query that fetches all daily docs in the date window from
  /// the user's subcollection. Each doc holds all metrics for that day.
  Stream<QuerySnapshot<Map<String, dynamic>>> _buildCombinedStream() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return const Stream.empty();
    final now = DateTime.now();
    final oldest = now.subtract(Duration(days: _daysBack - 1));
    String fmt(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .where(FieldPath.documentId, isGreaterThanOrEqualTo: fmt(oldest))
        .where(FieldPath.documentId, isLessThanOrEqualTo: fmt(now))
        .orderBy(FieldPath.documentId)
        .snapshots();
  }

  // ── Per-metric helpers ─────────────────────────────────────────────────────

  /// Filter docs by metricType from the combined daily snapshot.
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _docsFor(
    QuerySnapshot<Map<String, dynamic>>? snap,
    String metricType,
  ) {
    if (snap == null) return [];
    return snap.docs.where((d) => d.data().containsKey(metricType)).toList();
  }

  List<double> _vals(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    String metricType,
    String field,
  ) => docs
      .map(
        (d) =>
            ((d.data()[metricType] as Map?)?[field] as num?)?.toDouble() ?? 0.0,
      )
      .toList();

  double? _todayMetricValue(
    QuerySnapshot<Map<String, dynamic>>? snap,
    String metricType,
    String field,
  ) {
    if (snap == null) return null;
    final now = DateTime.now();
    final todayKey =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    for (final doc in snap.docs) {
      if (doc.id != todayKey) continue;
      return ((doc.data()[metricType] as Map?)?[field] as num?)?.toDouble();
    }
    return null;
  }

  /// Month view: only label Mondays to avoid x-axis crowding.
  // ── Daily mood helpers ─────────────────────────────────────────────────────
  List<Map<String, dynamic>> _dailyMoodPoints(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final points = <Map<String, dynamic>>[];

    for (final doc in docs) {
      final moodMap = doc.data()['mood'] as Map?;
      if (moodMap == null) continue;
      final period = doc.id;
      final entries = moodMap['entries'];
      final scores = <double>[];

      if (entries is List && entries.isNotEmpty) {
        for (final entry in entries) {
          if (entry is! Map) continue;
          final score = entry['score'];
          if (score is num) scores.add(score.toDouble());
        }
      }

      if (scores.isEmpty) {
        final avg = moodMap['avg'];
        if (avg is num) scores.add(avg.toDouble());
      }

      if (scores.isEmpty) continue;
      points.add({
        'score': _avg(scores),
        'dateTime':
            DateTime.tryParse(period) ?? DateTime.fromMillisecondsSinceEpoch(0),
      });
    }

    points.sort(
      (a, b) =>
          (a['dateTime'] as DateTime).compareTo(b['dateTime'] as DateTime),
    );
    return points;
  }

  List<double> _dailyMoodValues(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) => _dailyMoodPoints(docs).map((point) => point['score'] as double).toList();

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _heartRateDocs(
    QuerySnapshot<Map<String, dynamic>>? snapshot,
  ) {
    if (snapshot == null) return [];
    return snapshot.docs.where((doc) {
      final data = doc.data();
      return data.containsKey('heart_rate') ||
          data.containsKey('heart_rate_scan') ||
          data.containsKey('heart_rate_sources');
    }).toList();
  }

  List<Map<String, dynamic>> _heartRateEntries(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final points = <Map<String, dynamic>>[];
    for (final doc in docs) {
      final fallbackDate = DateTime.tryParse(doc.id);
      if (fallbackDate == null) continue;
      for (final reading in mergedHeartRateHistory(
        doc.data(),
        fallbackDate: fallbackDate,
      )) {
        points.add({
          'bpm': reading.bpm,
          'dateTime': reading.timestamp,
          'source': reading.source,
        });
      }
    }
    points.sort((a, b) {
      final aTime = a['dateTime'] as DateTime?;
      final bTime = b['dateTime'] as DateTime?;
      if (aTime == null) return -1;
      if (bTime == null) return 1;
      return aTime.compareTo(bTime);
    });
    return points;
  }

  double _avg(List<double> vals) =>
      vals.isEmpty ? 0 : vals.reduce((a, b) => a + b) / vals.length;

  bool _hasVisibleWhoopData(QuerySnapshot<Map<String, dynamic>>? snapshot) {
    if (snapshot == null) return false;
    if (_enabledKeyMetrics.contains('sleep')) {
      final sleepDocs = _docsFor(snapshot, 'sleep');
      if (sleepDocs.isNotEmpty &&
          (sleepDocs.last.data()['sleep'] as Map?)?['source'] == 'whoop') {
        return true;
      }
    }
    if (_enabledKeyMetrics.contains('heart_rate_scan')) {
      final entries = _heartRateEntries(_heartRateDocs(snapshot));
      if (entries.isNotEmpty && entries.last['source'] == 'whoop_ble') {
        return true;
      }
    }
    return false;
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Weight's label and values follow Settings → Units.
    context.select<ThemeController, Units>((c) => c.units);
    return Scaffold(
      backgroundColor: context.vivordoColors.page,
      body: CollapsingTitle(
        title: 'Metrics',
        threshold: 48,
        child: SafeArea(
          // With the iPhone Duo's side rail nothing covers the bottom edge, so the
          // page runs under it like a native list instead of stopping short of it.
          bottom: !DuoPose.of(context).trailingTabBar,
          child: _buildPanes(
            RefreshIndicator(
              onRefresh: hapticRefresh(
                () => _refreshHealthMetricsFromHealth(showFeedback: true),
              ),
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 26),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Large titles stop growing at 1.5x, as in iOS,
                              // and shrink rather than break mid-word.
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'Metrics',
                                  maxLines: 1,
                                  textScaler: MediaQuery.textScalerOf(
                                    context,
                                  ).clamp(maxScaleFactor: 1.5),
                                  style: TextStyle(
                                    fontSize: 34,
                                    fontWeight: FontWeight.w900,
                                    color: context.vivordoColors.textPrimary,
                                    letterSpacing: -1,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 2),
                              VisibleStreamBuilder<
                                QuerySnapshot<Map<String, dynamic>>
                              >(
                                stream: _allMetricsStream,
                                builder: (context, snapshot) {
                                  final style = TextStyle(
                                    fontSize: 15,
                                    color: context.vivordoColors.textSecondary,
                                  );
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _lastManualHealthRefresh == null
                                            ? 'Synced automatically'
                                            : _manualRefreshLabel()
                                                  .replaceFirst(
                                                    'Updated',
                                                    'Synced',
                                                  ),
                                        style: style,
                                      ),
                                      // Its own line, under the sync time.
                                      if (_hasVisibleWhoopData(
                                        snapshot.data,
                                      )) ...[
                                        const SizedBox(height: 4),
                                        Row(
                                          children: [
                                            Text('Data includes', style: style),
                                            const SizedBox(width: 7),
                                            const WhoopSourceBadge(
                                              compact: true,
                                            ),
                                          ],
                                        ),
                                      ],
                                    ],
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                        TextButton.icon(
                          key: widget.customizeKey,
                          onPressed: _isLoadingMetricOrder
                              ? null
                              : _showLayoutEditor,
                          icon: const Icon(
                            CupertinoIcons.slider_horizontal_3,
                            size: 18,
                          ),
                          label: const Text('Customize'),
                          style: TextButton.styleFrom(
                            foregroundColor: accentPurple,
                            textStyle: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 28),
                    VisibleStreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: _allMetricsStream,
                      builder: (_, metricsSnap) => _buildMetricsOverview(
                        metricsSnap.data,
                        loading:
                            metricsSnap.connectionState ==
                            ConnectionState.waiting,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The metric open in the pane across the hinge on an unfolded iPhone Duo;
  /// null shows Insights there.
  final _detail = ValueNotifier<Widget?>(null);

  /// Opens a metric's screen. On an unfolded Duo it takes the other pane,
  /// replacing the metric that was there, so the tiles stay in view.
  ///
  /// On a phone the card named [carry] grows into the screen, taking its
  /// [icon] and [number] along ([pushCardCarry]).
  void _openDetail(
    Widget screen, {
    String? carry,
    Widget? icon,
    Widget Function(double t)? iconAt,
    Widget? iconInner,
    String? number,
    TextStyle? numberStyle,
  }) {
    if (DuoPose.of(context).twoPane) {
      _detail.value = screen;
    } else if (carry == null) {
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => screen));
    } else {
      _carried.value = carry;
      pushCardCarry(
        context,
        from: _carryKeys(carry),
        page: screen,
        icon: icon,
        iconAt: iconAt,
        iconInner: iconInner,
        number: number,
        numberStyle: numberStyle,
        // These land on a chart, not where the other tiles' screens do.
        like: const {'physical', 'steps', 'active_calories'}.contains(carry)
            ? null
            : 'tile',
        // Under a metric screen's title, updated line and range switch.
        guess: carry == 'physical'
            ? null
            : Rect.fromLTWH(
                20,
                MediaQuery.paddingOf(context).top + kToolbarHeight + 96,
                MediaQuery.sizeOf(context).width - 40,
                180,
              ),
      ).whenComplete(() {
        if (mounted) _carried.value = null;
      });
    }
  }

  /// Each card's travelling parts, and the card that is out on its screen:
  /// it stays hidden here until it has come back.
  final _carryParts = <String, CarryKeys>{};
  final _carried = ValueNotifier<String?>(null);
  CarryKeys _carryKeys(String id) => _carryParts.putIfAbsent(id, CarryKeys.new);

  /// [card] with its place kept but nothing drawn while it's out.
  Widget _carrySource(String id, Widget card) => ValueListenableBuilder(
    valueListenable: _carried,
    child: KeyedSubtree(key: _carryKeys(id).card, child: card),
    builder: (context, out, child) =>
        Opacity(opacity: out == id ? 0 : 1, child: child),
  );

  /// The tiles alone on a phone; on an unfolded Duo they keep the right
  /// pane, where the closed phone had them, beside the metric they open.
  /// Keeps the tiles' state when the phone is folded or unfolded and they
  /// move between the single column and the right pane. Without it they
  /// were rebuilt from scratch and listened again to a data stream that had
  /// already ended, so Metrics sat on its spinner until the tab was left
  /// and reopened.
  final _tilesKey = GlobalKey();

  Widget _buildPanes(Widget metrics) {
    metrics = KeyedSubtree(key: _tilesKey, child: metrics);
    if (!DuoPose.of(context).twoPane) return metrics;
    return DuoPanes(
      cover: metrics,
      extra: DuoDetail.pane(
        _detail,
        ColoredBox(
          color: context.vivordoColors.page,
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 26, 0, 120),
            child: _buildInsightsSection(),
          ),
        ),
      ),
    );
  }

  Widget _buildInsightsSection() => KeyedSubtree(
    key: widget.insightsKey,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Insights',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 10),
        VisibleStreamBuilder<Map<String, Map<String, dynamic>>>(
          stream: _scoresStream,
          builder: (context, snapshot) {
            final scores = snapshot.data ?? _scores;
            return VisibleStreamBuilder<MetricWindow>(
              stream: _sleepWindow,
              builder: (context, window) {
                final days = window.data?.days;
                return Selector<ThemeController, bool>(
                  selector: (_, c) => c.showScoreNumbers,
                  builder: (context, showNumbers, _) => _buildInsightsCard(
                    scores == null
                        ? null
                        : metricsInsights(
                            scores,
                            DateTime.now(),
                            numbers: showNumbers,
                            nights: days == null ? null : patternNights(days),
                            ratings: days == null
                                ? const {}
                                : sleepRatings(days),
                          ),
                  ),
                );
              },
            );
          },
        ),
      ],
    ),
  );

  Widget _buildMetricsOverview(
    QuerySnapshot<Map<String, dynamic>>? snap, {
    required bool loading,
  }) {
    if (loading && snap == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(48),
          child: CupertinoActivityIndicator(),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        VisibleStreamBuilder<Map<String, Map<String, dynamic>>>(
          key: widget.physicalHealthKey,
          stream: _scoresStream,
          builder: (context, snapshot) {
            final scores = _scores = snapshot.data ?? _scores;
            return _buildPhysicalHealthHero(
              scores == null ? null : PhysicalHealthView.fromDays(scores),
            );
          },
        ),
        const SizedBox(height: 24),
        KeyedSubtree(
          key: widget.keyMetricsKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Key metrics',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 12),
              if (_enabledKeyMetrics.isEmpty)
                _buildNoKeyMetricsCard()
              else
                Builder(
                  builder: (context) {
                    final tiles = [
                      for (final metric in _keyMetricOrder.where(
                        _enabledKeyMetrics.contains,
                      ))
                        _buildKeyMetricFor(metric, snap),
                    ];
                    // Rows of two; both tiles in a row take the taller one's
                    // height, so each tile is only as tall as its text.
                    return Column(
                      children: [
                        for (var i = 0; i < tiles.length; i += 2)
                          Padding(
                            padding: EdgeInsets.only(
                              bottom: i + 2 < tiles.length ? 10 : 0,
                            ),
                            child: IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(child: tiles[i]),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: i + 1 < tiles.length
                                        ? tiles[i + 1]
                                        : const SizedBox.shrink(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
            ],
          ),
        ),
        if (!DuoPose.of(context).twoPane) ...[
          const SizedBox(height: 28),
          _buildInsightsSection(),
        ],
        if (snap == null || snap.docs.isEmpty) ...[
          const SizedBox(height: 18),
          _buildEmptyState(),
        ],
        const SizedBox(height: 120),
      ],
    );
  }

  /// Physical Health (docs/scores.md §7) in the spot Wellness had: the
  /// last 4 weeks of activity, strength, cardio fitness and sleep habits.
  Widget _buildPhysicalHealthHero(PhysicalHealthView? view) {
    final score = view?.score?.toDouble();
    final status = view?.status ?? 'Not enough data';
    final color = physicalHealthColor(context, score);
    final explanation =
        view?.heroLine ?? 'Sync your health data to see your Physical Health.';
    const numberStyle = TextStyle(
      fontSize: 40,
      height: 1,
      fontWeight: FontWeight.w900,
    );
    // The stroke the ring is drawn with here, and on the screen it opens.
    Widget ringAt(double t) => CircularProgressIndicator(
      value: score != null
          ? score / 100
          : view?.building == null
          ? 0
          : buildingProgress(view!.building!) / 100,
      strokeWidth: 8 + 2 * t,
      strokeCap: StrokeCap.round,
      color: color,
      backgroundColor: context.vivordoColors.cardMuted,
    );
    final Widget ringCentre = switch (view?.building) {
      final building? => BuildingRingCentre(building, width: 52),
      null => Container(
        width: 45,
        height: 45,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: .1),
        ),
        child: Icon(Icons.directions_run_rounded, color: color),
      ),
    };
    final keys = _carryKeys('physical');

    return _carrySource(
      'physical',
      Material(
        color: context.vivordoColors.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: context.vivordoColors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openDetail(
            const PhysicalHealthScreen(),
            carry: 'physical',
            iconAt: ringAt,
            iconInner: ringCentre,
            number: view?.building == null && score != null
                ? score.round().toString()
                : null,
            numberStyle: numberStyle,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Physical health',
                        style: TextStyle(
                          color: context.vivordoColors.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          // While building, the ring shows how far along.
                          if (view?.building == null)
                            Text(
                              score == null ? '--' : score.round().toString(),
                              key: keys.number,
                              style: numberStyle,
                            ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: .1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              status,
                              style: TextStyle(
                                color: color,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (view != null && view.score != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          view.note,
                          style: TextStyle(
                            color: view.note.startsWith('↓')
                                ? const Color(0xFFE91F3D)
                                : view.note.startsWith('↑')
                                ? greenColor
                                : context.vivordoColors.textSecondary,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        explanation,
                        style: TextStyle(
                          color: context.vivordoColors.textSecondary,
                          fontSize: 13,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 76,
                  height: 76,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      KeyedSubtree(key: keys.icon, child: ringAt(0)),
                      ringCentre,
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// "52–71 across 8 readings today" for the most recent BaaS-scored day.
  ///
  /// The stress score now accumulates through the day and resets each morning
  /// to the user's personal anchor, so a single number throws away most of
  /// what happened. `min`/`max`/`readings` have been on this document since
  /// v1, but every one of them held the same value because there was only
  /// ever one score per day — see StressScoreService._saveScore.
  ///
  /// Returns null when the day has fewer than two readings or no real spread,
  /// so pre-intraday history falls through to the usual comparison text
  /// instead of rendering a meaningless "61–61".
  String? _stressIntradayDetail(QuerySnapshot<Map<String, dynamic>>? snap) {
    final docs = _docsFor(snap, 'stress');
    if (docs.isEmpty) return null;

    final stress = docs.last.data()['stress'] as Map?;
    if (stress == null) return null;

    final lo = (stress['min'] as num?)?.toDouble();
    final hi = (stress['max'] as num?)?.toDouble();
    final n = (stress['readings'] as num?)?.toInt() ?? 0;
    if (lo == null || hi == null || n < 2) return null;
    if (hi - lo < 1.0) return 'Steady across $n readings today';

    return '${lo.round()}–${hi.round()} across $n readings today';
  }

  Widget _buildKeyMetricFor(
    String metric,
    QuerySnapshot<Map<String, dynamic>>? snap,
  ) {
    // Both come from the day's scores, so they update with them.
    if (metric == 'hrv' || metric == 'vo2max') {
      return VisibleStreamBuilder<Map<String, Map<String, dynamic>>>(
        stream: _scoresStream,
        builder: (context, snapshot) =>
            _buildScoreMetric(metric, snapshot.data ?? _scores),
      );
    }
    List<double> values;
    DateTime? latestAt;
    if (metric == 'heart_rate_scan') {
      final entries = _heartRateEntries(_heartRateDocs(snap));
      values = entries.map((entry) => entry['bpm'] as double).toList();
      latestAt = entries.lastOrNull?['dateTime'] as DateTime?;
    } else if (metric == 'mood') {
      values = _dailyMoodValues(_docsFor(snap, metric));
    } else {
      values = _vals(_docsFor(snap, metric), metric, _metricField(metric));
    }

    // Key metric tiles describe the current day. Resolve summed daily metrics
    // by today's document ID so a missing sync never falls back to yesterday.
    final todaySummedValue =
        metric == 'steps' ||
            metric == 'exercise_time' ||
            metric == 'active_calories'
        ? _todayMetricValue(snap, metric, 'sum') ?? 0
        : null;

    final title = switch (metric) {
      'steps' => 'Steps',
      'active_calories' => 'Active calories',
      'exercise_time' => 'Exercise',
      'heart_rate_scan' => 'Heart rate',
      'resting_heart_rate' => 'Resting heart rate',
      'blood_oxygen' => 'Blood oxygen',
      'respiratory_rate' => 'Respiratory rate',
      'body_fat' => 'Body fat',
      'vo2max' => 'VO₂ max',
      _ => _metricTitle(metric),
    };
    final value = todaySummedValue != null
        ? metric == 'steps'
              ? _formatCount(todaySummedValue)
              : _formatMetricValue(metric, todaySummedValue)
        : values.isEmpty
        ? 'No data'
        : metric == 'steps'
        ? _formatCount(values.last)
        : _formatMetricValue(metric, values.last);
    final detail = todaySummedValue != null
        ? todaySummedValue > 0
              ? _usualLine(metric, todaySummedValue) ??
                    _comparisonText(values, lowerIsBetter: false)
              : metric == 'active_calories'
              ? 'No active calories recorded today'
              : metric == 'steps'
              ? 'No steps recorded today'
              : 'No exercise recorded today'
        : values.isEmpty
        ? 'Not synced recently'
        // Any reading, not a resting one, so no resting range for it.
        : metric == 'heart_rate_scan'
        ? _latestReadingText(latestAt)
        : metric == 'resting_heart_rate'
        ? _heartRateStatus(values.last)
        : metric == 'stress'
        ? (_stressIntradayDetail(snap) ??
              _comparisonText(values, lowerIsBetter: true))
        : _usualLine(metric, values.last) ??
              _comparisonText(values, lowerIsBetter: metric == 'stress');
    return _buildKeyMetricTile(
      title: title,
      value: value,
      detail: detail,
      icon: _metricIcon(metric),
      color: _metricColor(metric),
      metric: metric,
      // From a tile they open on the day, where the tile's number is;
      // Steps and Active calories on the week, the number on today's bar.
      screen: switch (metric) {
        'steps' => const StepsDetailScreen(pickToday: true),
        'heart_rate_scan' => const HeartRateDetailScreen(),
        'active_calories' => const ActiveCaloriesDetailScreen(pickToday: true),
        'exercise_time' => const ExerciseDetailScreen(),
        'mood' => const MoodDetailScreen(),
        'sleep' => const SleepDetailScreen(),
        _ => null,
      },
    );
  }

  /// HRV against your usual (as Home's Capacity reads it) or VO₂ max for
  /// your age (as Physical Health reads it), from the newest day with one.
  Widget _buildScoreMetric(
    String metric,
    Map<String, Map<String, dynamic>>? scores,
  ) {
    final days = (scores?.keys.toList() ?? [])..sort();
    final today = localDayKey(DateTime.now());
    final yesterday = localDayKey(
      DateUtils.dateOnly(DateTime.now()).subtract(const Duration(days: 1)),
    );
    String value = 'No data';
    String detail = 'Needs a watch or ring that measures it';
    for (final day in days.reversed) {
      final score = scores![day];
      if (metric == 'hrv') {
        final capacity = score?['capacity'];
        final hrv = capacity is Map ? capacity['hrv'] : null;
        if (hrv is! num) continue;
        final normal = capacity['hrvNormal'];
        final versus = normal is num && normal > 0
            ? '${hrvVersus(hrv.toDouble(), normal.toDouble())} your usual'
            : 'Learning your usual';
        value = _formatMetricValue(metric, hrv.toDouble());
        detail = switch (day) {
          _ when day == today => versus[0].toUpperCase() + versus.substring(1),
          _ when day == yesterday => 'Yesterday · $versus',
          _ => '${DateFormat('EEE').format(DateTime.parse(day))} · $versus',
        };
      } else {
        final details = score?['physical']?['details'];
        final vo2 = details is Map ? details['vo2Max'] : null;
        if (vo2 is! num) continue;
        final estimate = details['vo2Source'] == 'estimate';
        final normal = details['vo2Normal'];
        value = estimate
            ? '≈ ${vo2.round()}'
            : _formatMetricValue(metric, vo2.toDouble());
        detail = normal is num && normal > 0
            ? '${vo2Level(vo2.toDouble(), normal.toDouble())} for your age'
            : estimate
            ? 'Estimated'
            : 'Latest reading';
      }
      break;
    }
    return _buildKeyMetricTile(
      title: metric == 'hrv' ? 'HRV' : 'VO₂ max',
      value: value,
      detail: detail,
      icon: _metricIcon(metric),
      color: _metricColor(metric),
      metric: metric,
      screen: metric == 'hrv'
          ? const HrvDetailScreen(initialRange: 0)
          : const Vo2MaxDetailScreen(),
    );
  }

  Widget _buildNoKeyMetricsCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.vivordoColors.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.vivordoColors.border),
      ),
      child: Row(
        children: [
          const Icon(CupertinoIcons.slider_horizontal_3, color: accentPurple),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Use Customize to choose the metrics shown here.',
              style: TextStyle(color: context.vivordoColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKeyMetricTile({
    required String title,
    required String value,
    required String detail,
    required IconData icon,
    required Color color,
    required String metric,
    Widget? screen,
  }) {
    final keys = _carryKeys(metric);
    final numberStyle = TextStyle(
      color: color,
      fontSize: 22,
      fontWeight: FontWeight.w900,
    );
    final bubble = Container(
      width: 43,
      height: 43,
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, color: color, size: 23),
    );
    // Two columns: past this size the labels break mid-word.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: _carrySource(
        metric,
        Material(
          color: context.vivordoColors.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: context.vivordoColors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: screen == null
                ? null
                : () => _openDetail(
                    screen,
                    carry: metric,
                    icon: bubble,
                    number: value,
                    numberStyle: numberStyle,
                  ),
            // As tall as its text; the row makes both tiles match.
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  KeyedSubtree(key: keys.icon, child: bubble),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          // 13, so "Active calories" stays on one line.
                          style: const TextStyle(fontSize: 13, height: 1.2),
                        ),
                        const SizedBox(height: 2),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            value,
                            key: keys.number,
                            maxLines: 1,
                            style: numberStyle,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          detail,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.vivordoColors.textSecondary,
                            fontSize: 12,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// [insights] is null while the scores load (metrics_insights.dart).
  Widget _buildInsightsCard(List<MetricsInsight>? insights) {
    if (insights == null) return const SizedBox(height: 70);
    final rows = insights.isEmpty
        ? [
            _insightRow(
              icon: CupertinoIcons.chart_bar_alt_fill,
              color: accentPurple,
              text:
                  'Insights appear after about a week of sleep and activity '
                  'data.',
            ),
          ]
        : [
            for (final insight in insights)
              _insightRow(
                icon: switch (insight.kind) {
                  MetricsInsightKind.sleep => CupertinoIcons.moon_fill,
                  MetricsInsightKind.energy => CupertinoIcons.bolt_fill,
                  MetricsInsightKind.effort => CupertinoIcons.calendar,
                  MetricsInsightKind.afterHours =>
                    CupertinoIcons.moon_stars_fill,
                  MetricsInsightKind.physical => Icons.directions_run_rounded,
                },
                color: switch (insight.tone) {
                  MetricsInsightTone.concern => const Color(0xFFE08600),
                  MetricsInsightTone.good => const Color(0xFF16B877),
                  MetricsInsightTone.neutral => accentPurple,
                },
                text: insight.text,
                action: switch (insight.action) {
                  MetricsInsightAction.tagSick => (
                    label: 'Tag sick',
                    onTap: () => tagLastNightSick(context),
                  ),
                  null => null,
                },
              ),
          ];
    return Container(
      decoration: BoxDecoration(
        color: context.vivordoColors.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.vivordoColors.border),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 68,
                color: context.vivordoColors.border,
              ),
            rows[i],
          ],
        ],
      ),
    );
  }

  Widget _insightRow({
    required IconData icon,
    required Color color,
    required String text,
    ({String label, VoidCallback onTap})? action,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withValues(alpha: .1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 15)),
                if (action != null)
                  TextButton(
                    onPressed: action.onTap,
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 36),
                      foregroundColor: accentPurple,
                    ),
                    child: Text(action.label),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatCount(double value) {
    final digits = value.round().toString();
    return digits.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  }

  Map<String, AchievementMetricDay>? _history;

  /// A tile's second line against the last 28 days (today left out), or
  /// null when the metric has no history here or under a week of it.
  String? _usualLine(String metric, double today) {
    final kind = switch (metric) {
      'steps' => HistoryMetric.steps,
      'active_calories' => HistoryMetric.calories,
      'exercise_time' => HistoryMetric.exercise,
      'sleep' => HistoryMetric.sleep,
      'mood' => HistoryMetric.mood,
      _ => null,
    };
    final history = _history;
    if (kind == null || history == null) return null;
    final now = DateUtils.dateOnly(DateTime.now());
    final from = now.subtract(const Duration(days: 28));
    final values = [
      for (final MapEntry(:key, :value) in history.entries)
        if (DateTime.tryParse(key) case final day?
            when !day.isBefore(from) && day.isBefore(now))
          if (kind.of(value) case final v? when v > 0) v.toDouble(),
    ];
    if (values.length < 7) return null;
    final usual = _avg(values);
    return switch (kind) {
      HistoryMetric.sleep => switch (((today - usual) * 60).round()) {
        final d when d.abs() < 15 => 'About your usual',
        final d =>
          '${hoursMinutes(d.abs() / 60)} ${d > 0 ? 'more' : 'less'} than usual',
      },
      HistoryMetric.mood => switch (today - usual) {
        final d when d.abs() < 5 => 'About your usual',
        final d => d > 0 ? 'Above your usual' : 'Below your usual',
      },
      // Today is still under way, so the usual is given, not judged against.
      // The unit is on the value above, and the line has to fit the tile.
      _ => 'Usual ${kind.number(usual)} a day',
    };
  }

  String _comparisonText(List<double> values, {required bool lowerIsBetter}) {
    if (values.length < 2) return 'Today';
    final usual = _avg(values.sublist(0, values.length - 1));
    if (usual == 0) return 'Today';
    final percent = ((values.last - usual) / usual * 100).round();
    if (percent == 0) return 'About usual';
    final favorable = lowerIsBetter ? percent < 0 : percent > 0;
    return '${percent > 0 ? '↑' : '↓'} ${percent.abs()}% vs usual${favorable ? '' : ''}';
  }

  String _latestReadingText(DateTime? at) {
    if (at == null) return 'Latest reading';
    final local = at.toLocal();
    final time = DateFormat.jm().format(local);
    return DateUtils.isSameDay(local, DateTime.now())
        ? 'Latest reading, $time'
        : 'Latest reading, ${DateFormat.E().format(local)} $time';
  }

  String _heartRateStatus(double? bpm) {
    if (bpm == null) return 'No recent reading';
    if (bpm < 60) return 'Below typical resting range';
    if (bpm <= 100) return 'Within typical resting range';
    return 'Above typical resting range';
  }

  String _metricTitle(String key) {
    switch (key) {
      case 'stress':
        return 'Stress Levels';
      case 'mood':
        return 'Mood';
      case 'wellness':
        return 'Wellness';
      case 'steps':
        return 'Daily Steps';
      case 'active_calories':
        return 'Active Calories (kcal)';
      case 'exercise_time':
        return 'Exercise Time (min)';
      case 'heart_rate':
        return 'Heart Rate (bpm)';
      case 'heart_rate_scan':
        return 'Heart Rate';
      case 'resting_heart_rate':
        return 'Resting Heart Rate (bpm)';
      case 'hrv':
        return 'HRV (ms)';
      case 'blood_oxygen':
        return 'Blood Oxygen SpO2 (%)';
      case 'respiratory_rate':
        return 'Respiratory Rate (brpm)';
      case 'sleep':
        return 'Sleep';
      case 'weight':
        return 'Weight (${context.read<ThemeController>().units.bodyWeightLabel})';
      case 'body_fat':
        return 'Body Fat (%)';
      case 'vo2max':
        return 'VO2 Max (ml/kg/min)';
      default:
        return key;
    }
  }

  Color _metricColor(String key) {
    switch (key) {
      case 'stress':
        return accentPurple;
      case 'mood':
        return const Color(0xFFF97316);
      case 'wellness':
        return Colors.teal;
      case 'steps':
        return Colors.blueAccent;
      case 'active_calories':
        return const Color(0xFFF97316);
      case 'exercise_time':
        return const Color(0xFFFF9500);
      case 'heart_rate':
      case 'heart_rate_scan':
        return Colors.redAccent;
      case 'resting_heart_rate':
        return const Color(0xFFFF6B6B);
      case 'hrv':
        return greenColor;
      case 'blood_oxygen':
        return const Color(0xFF06B6D4);
      case 'respiratory_rate':
        return const Color(0xFF0EA5E9);
      case 'sleep':
        return const Color(0xFF5B42F3);
      case 'weight':
        return const Color(0xFFA78BFA);
      case 'body_fat':
        return const Color(0xFFFBBF24);
      case 'vo2max':
        return const Color(0xFF06B6D4);
      default:
        return accentPurple;
    }
  }

  String _metricField(String key) {
    const summed = {'steps', 'active_calories', 'exercise_time'};
    return summed.contains(key) ? 'sum' : 'avg';
  }

  Future<void> _showLayoutEditor() async {
    final draft = {..._enabledKeyMetrics};
    final draftOrder = [..._keyMetricOrder];
    final result = await showModalBottomSheet<_KeyMetricPreferences>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => Material(
          color: context.vivordoColors.card,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.82,
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 42,
                    height: 5,
                    decoration: BoxDecoration(
                      color: context.vivordoColors.border,
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Customize key metrics',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              SizedBox(height: 3),
                              Text(
                                'Toggle metrics or hold and drag to reorder.',
                                style: TextStyle(fontSize: 13, color: textGrey),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(
                            context,
                            _KeyMetricPreferences(draft, draftOrder),
                          ),
                          child: const Text('Done'),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      itemCount: draftOrder.length,
                      onReorderItem: (oldIndex, newIndex) => setModalState(() {
                        final metric = draftOrder.removeAt(oldIndex);
                        draftOrder.insert(newIndex, metric);
                      }),
                      itemBuilder: (context, index) {
                        final metric = draftOrder[index];
                        final color = _metricColor(metric);
                        final enabled = draft.contains(metric);
                        return Material(
                          key: ValueKey('customize-$metric'),
                          color: context.vivordoColors.card,
                          child: Column(
                            children: [
                              ReorderableDelayedDragStartListener(
                                index: index,
                                child: SwitchListTile.adaptive(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  value: enabled,
                                  onChanged: (value) => setModalState(() {
                                    if (value) {
                                      draft.add(metric);
                                    } else {
                                      draft.remove(metric);
                                    }
                                  }),
                                  activeTrackColor: accentPurple,
                                  secondary: Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Icon(
                                      _metricIcon(metric),
                                      size: 20,
                                      color: color,
                                    ),
                                  ),
                                  title: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          _customizeMetricTitle(metric),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Icon(
                                        CupertinoIcons.line_horizontal_3,
                                        color:
                                            context.vivordoColors.textSecondary,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              Divider(
                                height: 1,
                                indent: 64,
                                color: context.vivordoColors.border,
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (!mounted) return;
    if (result == null) return;
    final enabledChanged = !setEquals(result.enabled, _enabledKeyMetrics);
    final orderChanged = !listEquals(result.order, _keyMetricOrder);
    if (!enabledChanged && !orderChanged) return;
    setState(() {
      _enabledKeyMetrics = {...result.enabled};
      _keyMetricOrder = [...result.order];
    });
    try {
      await _saveKeyMetrics(result.enabled, result.order);
    } catch (e) {
      debugPrint('Could not save metric preferences: $e');
      if (!mounted) return;
      showToast(
        context,
        "Couldn't save your metric choices. Try again.",
        kind: ToastKind.error,
      );
    }
  }

  String _customizeMetricTitle(String metric) => switch (metric) {
    'stress' => 'Stress',
    'mood' => 'Mood',
    'wellness' => 'Wellness',
    'steps' => 'Steps',
    'active_calories' => 'Active calories',
    'exercise_time' => 'Exercise minutes',
    'heart_rate_scan' => 'Heart rate',
    'resting_heart_rate' => 'Resting heart rate',
    'hrv' => 'Heart rate variability',
    'blood_oxygen' => 'Blood oxygen',
    'respiratory_rate' => 'Respiratory rate',
    'sleep' => 'Sleep',
    'weight' => 'Weight',
    'body_fat' => 'Body fat',
    'vo2max' => 'VO₂ max',
    _ => metric,
  };

  /// Returns a chart card if the metric has data, otherwise SizedBox.shrink().
  String _formatMetricValue(String metricType, double value) {
    String number({int decimals = 0}) => decimals == 0
        ? value.round().toString()
        : value.toStringAsFixed(decimals);

    switch (metricType) {
      case 'steps':
        return number();
      case 'active_calories':
        return '${number()} kcal';
      case 'exercise_time':
        return '${number()} min';
      case 'heart_rate':
      case 'heart_rate_scan':
      case 'resting_heart_rate':
        return '${number()} bpm';
      case 'hrv':
        return '${number()} ms';
      case 'blood_oxygen':
        return '${number()}%';
      case 'respiratory_rate':
        return '${number()} brpm';
      case 'sleep':
        return hoursMinutes(value);
      case 'weight':
        return context.read<ThemeController>().units.formatBodyWeight(value);
      case 'body_fat':
        return '${number(decimals: 1)}%';
      case 'vo2max':
        return number(decimals: 1);
      case 'stress':
      case 'mood':
      case 'wellness':
        return number();
      default:
        return value == value.roundToDouble() ? number() : number(decimals: 1);
    }
  }

  IconData _metricIcon(String key) {
    switch (key) {
      case 'steps':
        return Icons.directions_walk_rounded;
      case 'active_calories':
        return CupertinoIcons.flame_fill;
      case 'exercise_time':
        return Icons.fitness_center_rounded;
      case 'heart_rate':
      case 'heart_rate_scan':
        return CupertinoIcons.heart_fill;
      case 'resting_heart_rate':
        return CupertinoIcons.heart;
      case 'hrv':
        return CupertinoIcons.waveform_path_ecg;
      case 'blood_oxygen':
        return CupertinoIcons.wind;
      case 'respiratory_rate':
        return CupertinoIcons.wind;
      case 'sleep':
        return CupertinoIcons.moon_fill;
      case 'weight':
        return Icons.monitor_weight_rounded;
      case 'body_fat':
        return CupertinoIcons.percent;
      case 'vo2max':
        return CupertinoIcons.speedometer;
      case 'stress':
        return CupertinoIcons.lightbulb_fill;
      case 'mood':
        return CupertinoIcons.smiley;
      case 'wellness':
        return Icons.spa_rounded;
      default:
        return CupertinoIcons.waveform_path_ecg;
    }
  }

  Widget _buildEmptyState() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: context.vivordoColors.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.vivordoColors.border),
      ),
      child: Column(
        children: [
          Icon(
            CupertinoIcons.chart_bar_fill,
            size: 48,
            color: context.vivordoColors.textSecondary,
          ),
          const SizedBox(height: 16),
          Text(
            'No data for this period',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: context.vivordoColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Complete a scan, log your mood, or connect Apple Health to see your metrics here.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: textGrey, height: 1.5),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  ),
                  icon: const Icon(
                    CupertinoIcons.shield_lefthalf_fill,
                    size: 16,
                  ),
                  label: const Text('Connect Health'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: accentPurple,
                    side: const BorderSide(color: accentPurple),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _KeyMetricPreferences {
  const _KeyMetricPreferences(this.enabled, this.order);

  final Set<String> enabled;
  final List<String> order;
}

// ─────────────────────────────────────────────────────────────────────────────
// _AreaChart — from dev, unchanged
// ─────────────────────────────────────────────────────────────────────────────

class _AreaChart extends StatefulWidget {
  final List<double> values;
  final double maxY;
  final Color color;
  final List<String> labels;

  const _AreaChart({
    required this.values,
    required this.maxY,
    required this.color,
    required this.labels,
  });

  @override
  State<_AreaChart> createState() => _AreaChartState();
}

class _AreaChartState extends State<_AreaChart>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  int? _selectedIndex;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _animation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
    _controller.forward();
  }

  @override
  void didUpdateWidget(_AreaChart old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.values, widget.values)) {
      if (_selectedIndex != null && _selectedIndex! >= widget.values.length) {
        _selectedIndex = null;
      }
      _controller.forward(from: 0);
    }
  }

  void _selectPoint(double localX, double width) {
    if (widget.values.isEmpty) return;
    const leftPad = _AreaChartPainter.leftPad;
    final chartWidth = width - leftPad;
    final index = widget.values.length == 1
        ? 0
        : (((localX - leftPad) / chartWidth) * (widget.values.length - 1))
              .round()
              .clamp(0, widget.values.length - 1);
    if (index == _selectedIndex) return;
    HapticFeedback.selectionClick();
    setState(() => _selectedIndex = index);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (details) =>
            _selectPoint(details.localPosition.dx, constraints.maxWidth),
        onHorizontalDragStart: (details) =>
            _selectPoint(details.localPosition.dx, constraints.maxWidth),
        onHorizontalDragUpdate: (details) =>
            _selectPoint(details.localPosition.dx, constraints.maxWidth),
        child: AnimatedBuilder(
          animation: _animation,
          builder: (_, _) => CustomPaint(
            painter: _AreaChartPainter(
              values: widget.values,
              maxY: widget.maxY,
              color: widget.color,
              labels: widget.labels,
              progress: _animation.value,
              selectedIndex: _selectedIndex,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _AreaChartPainter extends CustomPainter {
  final List<double> values;
  final double maxY;
  final Color color;
  final List<String> labels;
  final double progress;
  final int? selectedIndex;

  static const double labelHeight = 22;
  static const double leftPad = 36;

  _AreaChartPainter({
    required this.values,
    required this.maxY,
    required this.color,
    required this.labels,
    required this.progress,
    required this.selectedIndex,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final chartH = size.height - labelHeight;
    final chartW = size.width - leftPad;

    // Grid lines — light translucent for a modern look
    final gridPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.06)
      ..strokeWidth = 0.8;
    const gridLines = 4;
    for (int i = 0; i <= gridLines; i++) {
      final y = chartH * i / gridLines;
      canvas.drawLine(Offset(leftPad, y), Offset(size.width, y), gridPaint);
      final tp = TextPainter(
        textScaler: chartTextScaler,
        text: TextSpan(
          text: '${(maxY * (1 - i / gridLines)).round()}',
          style: TextStyle(fontSize: 11, color: Colors.grey.shade400),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(0, y - 5));
    }

    if (values.isEmpty) return;

    final n = values.length;
    final pts = List.generate(n, (i) {
      final x = n == 1 ? leftPad + chartW / 2 : leftPad + chartW * i / (n - 1);
      final y = chartH * (1 - (values[i] / maxY).clamp(0.0, 1.0));
      return Offset(x, y);
    });

    if (pts.length == 1) {
      canvas.drawCircle(pts.first, 6, Paint()..color = color);
    } else {
      final linePath = _smoothPath(pts);
      final pathMetrics = linePath.computeMetrics().toList();
      if (pathMetrics.isEmpty) return;
      final animatedLine = pathMetrics.first.extractPath(
        0,
        pathMetrics.first.length * progress,
      );

      final fillPath = Path.from(animatedLine)
        ..lineTo(pts.last.dx, chartH)
        ..lineTo(leftPad, chartH)
        ..close();
      canvas.drawPath(
        fillPath,
        Paint()
          ..shader = ui.Gradient.linear(Offset.zero, Offset(0, chartH), [
            color.withValues(alpha: 0.28),
            color.withValues(alpha: 0.0),
          ])
          ..style = PaintingStyle.fill,
      );

      canvas.drawPath(
        animatedLine,
        Paint()
          ..color = color
          ..strokeWidth = 2.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // X-axis labels — skip empty strings (used for month view non-Monday points)
    if (labels.length == n) {
      final labelStyle = TextStyle(fontSize: 11, color: Colors.grey.shade500);
      for (int i = 0; i < n; i++) {
        if (labels[i].isEmpty) continue;
        final tp = TextPainter(
          textScaler: chartTextScaler,
          text: TextSpan(text: labels[i], style: labelStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(pts[i].dx - tp.width / 2, chartH + 6));
      }
    }

    final selected = selectedIndex;
    if (selected != null && selected >= 0 && selected < pts.length) {
      _drawSelection(canvas, size, chartH, pts[selected], selected);
    }
  }

  void _drawSelection(
    Canvas canvas,
    Size size,
    double chartH,
    Offset point,
    int index,
  ) {
    canvas.drawLine(
      Offset(point.dx, 0),
      Offset(point.dx, chartH),
      Paint()
        ..color = color.withValues(alpha: 0.35)
        ..strokeWidth = 1,
    );
    canvas.drawCircle(point, 7, Paint()..color = Colors.white);
    canvas.drawCircle(point, 4.5, Paint()..color = color);

    final value = values[index];
    final valueText = value == value.roundToDouble()
        ? value.toInt().toString()
        : value.toStringAsFixed(1);
    final label = labels.length == values.length && labels[index].isNotEmpty
        ? labels[index]
        : 'Day ${index + 1}';
    final painter = TextPainter(
      textScaler: chartTextScaler,
      text: TextSpan(
        text: '$label: $valueText',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    const horizontalPadding = 9.0;
    const tooltipHeight = 26.0;
    final tooltipWidth = painter.width + horizontalPadding * 2;
    final left = (point.dx - tooltipWidth / 2).clamp(
      leftPad,
      size.width - tooltipWidth,
    );
    final top = (point.dy - 34).clamp(2.0, chartH - tooltipHeight);
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(left, top, tooltipWidth, tooltipHeight),
      const Radius.circular(6),
    );
    canvas.drawRRect(rect, Paint()..color = const Color(0xEB1C1C1E));
    painter.paint(
      canvas,
      Offset(
        left + horizontalPadding,
        top + (tooltipHeight - painter.height) / 2,
      ),
    );
  }

  Path _smoothPath(List<Offset> pts) {
    if (pts.length == 1) {
      return Path()..moveTo(pts[0].dx, pts[0].dy);
    }
    final path = Path()..moveTo(pts[0].dx, pts[0].dy);
    for (int i = 0; i < pts.length - 1; i++) {
      final cp1 = Offset((pts[i].dx + pts[i + 1].dx) / 2, pts[i].dy);
      final cp2 = Offset((pts[i].dx + pts[i + 1].dx) / 2, pts[i + 1].dy);
      path.cubicTo(
        cp1.dx,
        cp1.dy,
        cp2.dx,
        cp2.dy,
        pts[i + 1].dx,
        pts[i + 1].dy,
      );
    }
    return path;
  }

  @override
  bool shouldRepaint(_AreaChartPainter old) =>
      old.progress != progress ||
      old.selectedIndex != selectedIndex ||
      !listEquals(old.values, values) ||
      !listEquals(old.labels, labels);
}
