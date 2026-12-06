import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../src/utils/day_effort.dart';
import '../src/utils/score_breakdown.dart';
import '../src/utils/server_capacity.dart';
import '../theme/vivordo_theme.dart';
import '../widgets/apple_ui.dart';
import '../widgets/daily_brief_card.dart';
import '../widgets/home_capacity_card.dart';
import '../widgets/score_breakdown_sheet.dart';
import '../widgets/score_history.dart';

/// Capacity in full, opened from Home's Capacity card: what's left now,
/// today from this morning to tonight with what took it and what's still
/// booked, why this morning's score is what it is, and earlier mornings.
class CapacityScreen extends StatefulWidget {
  const CapacityScreen({
    super.key,
    required this.capacity,
    required this.live,
    required this.onInfoTap,
    this.path = const [],
    this.evening = false,
    this.spent = const [],
    this.ahead = const [],
    this.showNumbers = true,
    this.history,
  });

  /// This morning's Capacity from the server; null until it has one.
  final ServerCapacity? capacity;

  /// Capacity as it stands now; null until today's plan has loaded.
  final CapacityLeft? live;

  /// [capacityLeftPath]: now, then each step down still booked today.
  final List<({DateTime at, double left})> path;

  /// Past the end-of-day time with nothing timed left.
  final bool evening;

  /// What has taken Effort so far ([effortBreakdown], activity included)
  /// and what's still booked ([demandBreakdown]).
  final List<BreakdownRow> spent, ahead;

  /// Off in words mode: states instead of scores.
  final bool showNumbers;
  final VoidCallback onInfoTap;

  /// Earlier mornings; null leaves the card out.
  final Widget? history;

  @override
  State<CapacityScreen> createState() => _CapacityScreenState();
}

class _CapacityScreenState extends State<CapacityScreen>
    with SingleTickerProviderStateMixin {
  static const _pale = Color(0xFFDCD6FF);
  var _showAhead = false;
  final _scroll = ScrollController();

  /// Draws the details in, one after another: the cards as soon as Home
  /// has faded out behind the growing tile, what's inside the tile once it
  /// has landed.
  late final _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );
  Animation<double>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_route != null || _enter.isAnimating || _enter.isCompleted) return;
    final route = ModalRoute.of(context);
    final opening = route?.animation;
    if (MediaQuery.disableAnimationsOf(context)) {
      _enter.value = 1;
      // A route with Heroes builds its first frame offstage, where its
      // animation reads as complete before it has started.
    } else if (opening == null || (opening.isCompleted && !route!.offstage)) {
      _enter.forward();
    } else {
      _route = opening
        ..addListener(_routeMoved)
        ..addStatusListener(_routeSettled);
    }
  }

  /// Home's fade-out ends [_homeGone] of the way through the opening.
  static const _homeGone = .45;
  var _landed = false;

  void _routeMoved() {
    final route = _route!;
    if (route.status == AnimationStatus.forward &&
        route.value >= _homeGone &&
        _enter.isDismissed) {
      _enter.forward();
    }
  }

  void _routeSettled(AnimationStatus status) {
    if (!status.isCompleted || !mounted || _landed) return;
    _landed = true;
    // A soft tap as the tile lands.
    HapticFeedback.lightImpact();
    if (_enter.isDismissed) _enter.forward();
  }

  var _leaving = false;

  /// The opening in reverse: the details fade back out, and as they go
  /// the tile shrinks back into Home's card.
  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    if (_enter.value > 0 && !MediaQuery.disableAnimationsOf(context)) {
      _enter
        ..reverseDuration = const Duration(milliseconds: 220)
        ..reverse();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _route
      ?..removeListener(_routeMoved)
      ..removeStatusListener(_routeSettled);
    _enter.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// [child] fading up into place: the cards ([order] 1 on) one after
  /// another, what's inside the tile (0) from about when it lands.
  Widget _reveal(int order, Widget child) {
    final start = order == 0 ? .42 : ((order - 1) * .1).clamp(0.0, .5);
    final shown = CurvedAnimation(
      parent: _enter,
      curve: Interval(start, start + .5, curve: Curves.easeOutCubic),
      // Leaving: everything goes together, quickly, before the tile shrinks.
      reverseCurve: Curves.easeIn,
    );
    return AnimatedBuilder(
      animation: shown,
      child: child,
      builder: (context, child) => Opacity(
        opacity: shown.value,
        child: Transform.translate(
          offset: Offset(0, 18 * (1 - shown.value)),
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    return PopScope(
      // Going back draws the details out first, then lets the tile shrink.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: colors.page,
        // The purple runs up behind the bar, so Home's card can grow into
        // all of it; the bar only takes the hero's top colour once the page
        // has scrolled under it.
        extendBodyBehindAppBar: true,
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(kToolbarHeight),
          child: ListenableBuilder(
            listenable: _scroll,
            builder: (context, _) => AppBar(
              backgroundColor: _scroll.hasClients && _scroll.offset > 0
                  ? capacityGradient(
                      Theme.of(context).brightness == Brightness.light,
                    ).first
                  : Colors.transparent,
              foregroundColor: Colors.white,
              surfaceTintColor: Colors.transparent,
              scrolledUnderElevation: 0,
              elevation: 0,
              centerTitle: true,
              systemOverlayStyle: SystemUiOverlayStyle.light,
              title: const Text(
                'Capacity',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              actions: [
                IconButton(
                  tooltip: 'About Capacity',
                  onPressed: widget.onInfoTap,
                  icon: const Icon(CupertinoIcons.info, size: 22),
                ),
              ],
            ),
          ),
        ),
        body: Stack(
          children: [
            SingleChildScrollView(
              controller: _scroll,
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + 24,
              ),
              child: Column(
                children: [
                  if (widget.capacity case final capacity?) ...[
                    _hero(capacity),
                    if (widget.live case final live?)
                      _reveal(1, _card(_today(live))),
                    _reveal(2, _card(_why(capacity))),
                  ] else
                    _emptyHero(),
                  if (widget.history case final history?)
                    _reveal(
                      3,
                      _card([_title('Your Capacity History'), history]),
                    ),
                  _reveal(
                    4,
                    _card([
                      Semantics(
                        button: true,
                        child: InkWell(
                          onTap: widget.onInfoTap,
                          child: Row(
                            children: [
                              Expanded(child: _title('How Capacity works')),
                              Icon(
                                CupertinoIcons.chevron_right,
                                size: 16,
                                color: colors.textSecondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ]),
                  ),
                ],
              ),
            ),
            // The custom transition has no iOS back swipe of its own.
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 20,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragEnd: (drag) {
                  if ((drag.primaryVelocity ?? 0) > 0) {
                    Navigator.of(context).maybePop();
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card(List<Widget> children) => Container(
    margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: context.vivordoColors.card,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  Widget _title(String text) => Text(
    text,
    style: TextStyle(
      fontSize: 17,
      fontWeight: FontWeight.w700,
      color: context.vivordoColors.textPrimary,
    ),
  );

  Widget _note(String text) => Text(
    text,
    style: TextStyle(
      fontSize: 13,
      height: 1.35,
      color: context.vivordoColors.textSecondary,
    ),
  );

  /// Before today's score: what it's waiting for.
  Widget _emptyHero() => CapacityBackdrop(
    card: false,
    child: Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + kToolbarHeight + 24,
        24,
        32,
      ),
      child: Column(
        children: [
          capacityHero(
            capacityHeadlineHero,
            FittedBox(
              child: const Text(
                'No Capacity yet',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          _reveal(
            0,
            const Text(
              'It appears once last night’s sleep or your check-in is in.',
              textAlign: TextAlign.center,
              style: TextStyle(color: _pale, fontSize: 15, height: 1.3),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _hero(ServerCapacity capacity) {
    final live = widget.live;
    final numbers = widget.showNumbers;
    final started = briefEnergyState(
      capacity: capacity.score,
      usual: capacity.usual?.round(),
      recovering: capacity.bigDay != null,
    );
    final left = math.max(0.0, live?.left ?? capacity.score.toDouble());
    final tonight = live?.byTonight.round() ?? 0;
    final headline = live == null
        ? started.word
        : widget.evening
        ? 'Day wrapped up'
        : capacityLeftWords(live).word;
    final startedLine = numbers
        ? capacityStartedLine(capacity.score, capacity.usual)
        : 'This morning: ${started.word.toLowerCase()}';
    return CapacityBackdrop(
      card: false,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(
          8,
          MediaQuery.paddingOf(context).top + kToolbarHeight + 8,
          8,
          24,
        ),
        child: Column(
          children: [
            if (numbers) ...[
              Semantics(
                label: live == null
                    ? 'Capacity ${capacity.score} today'
                    : 'Capacity: ${left.round()} left, started today at '
                          '${capacity.score}',
                child: ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: 184,
                    child: capacityHero(
                      capacityRingHero,
                      LayoutBuilder(
                        builder: (context, box) => CustomPaint(
                          painter: CapacityRingPainter(
                            morning: capacity.score.toDouble(),
                            left: left,
                            booked: live?.booked ?? 0,
                            stroke: box.maxWidth * 14 / 184,
                          ),
                          child: Padding(
                            // Keeps the text inside the ring at large text sizes.
                            padding: EdgeInsets.all(box.maxWidth * 30 / 184),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${left.round()}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 60,
                                      height: 1,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -1.5,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    live == null ? 'today' : 'left',
                                    style: const TextStyle(
                                      color: _pale,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
            ],
            capacityHero(
              capacityHeadlineHero,
              FittedBox(
                child: Text(
                  headline,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            _reveal(
              0,
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  !numbers || live == null || widget.evening
                      ? startedLine
                      : tonight < 0
                      ? '${-tonight} over what\'s left · '
                            '${live.booked.round()} still booked'
                      : 'About $tonight free by tonight · '
                            '${live.booked.round()} still booked',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: _pale,
                    fontSize: 15,
                    height: 1.3,
                  ),
                ),
              ),
            ),
            if (numbers && live != null) ...[
              const SizedBox(height: 18),
              _reveal(
                0,
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    // Three columns: past this size the labels would truncate.
                    child: MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.25,
                      child: Row(
                        children: [
                          _stat('Started at', capacity.score),
                          _stat('Spent so far', live.spent.round()),
                          _stat('Still booked', live.booked.round()),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (!widget.evening) ...[
                const SizedBox(height: 12),
                _reveal(
                  0,
                  Text(
                    startedLine,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: _pale, fontSize: 13),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _stat(String label, int value) => Expanded(
    child: Semantics(
      label: '$label $value',
      excludeSemantics: true,
      child: Column(
        children: [
          Text(
            '$value',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: _pale, fontSize: 12)),
        ],
      ),
    ),
  );

  /// The day's line, then what took it or what's still booked.
  List<Widget> _today(CapacityLeft live) {
    final colors = context.vivordoColors;
    final numbers = widget.showNumbers;
    final rows = _showAhead ? widget.ahead : widget.spent;
    final total = _showAhead ? live.booked : live.spent;
    final whole = wholePoints(rows, total.round());
    final states = numbers ? null : breakdownWords(rows, signed: false);
    final small = TextStyle(fontSize: 12, color: colors.textSecondary);
    return [
      _title('Through today'),
      const SizedBox(height: 14),
      ExcludeSemantics(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 1100),
          curve: Curves.easeInOutCubic,
          builder: (context, progress, _) => SizedBox(
            height: 96,
            width: double.infinity,
            child: CustomPaint(
              painter: CapacityDayCurvePainter(
                live: live,
                path: widget.path,
                progress: progress,
                color: VivordoTheme.brand,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text('This morning', style: small),
          Text('Tonight', style: small),
        ],
      ),
      const SizedBox(height: 14),
      AppSegmented<bool>(
        segments: {
          false: numbers ? 'Spent · ${live.spent.round()}' : 'Spent',
          true: numbers
              ? 'Still to come · ${live.booked.round()}'
              : 'Still to come',
        },
        value: _showAhead,
        onChanged: (ahead) => setState(() => _showAhead = ahead),
      ),
      const SizedBox(height: 8),
      if (rows.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: _note(
            _showAhead
                ? 'Nothing else is booked today.'
                : 'Nothing has taken effort yet today.',
          ),
        )
      else ...[
        for (final row in rows)
          BreakdownRowView(
            row: row,
            signed: false,
            whole: whole[row],
            state: states?[row],
          ),
        const SizedBox(height: 8),
        _note('Tap an event to change its type.'),
      ],
    ];
  }

  /// This morning's score, part by part against your usual.
  List<Widget> _why(ServerCapacity capacity) {
    final numbers = widget.showNumbers;
    final rows = capacity.breakdown;
    final states = numbers ? null : breakdownWords(rows, signed: true);
    final usual = capacity.usual?.round();
    return [
      _title(
        numbers ? 'Why ${capacity.score} this morning' : 'Why this morning',
      ),
      const SizedBox(height: 2),
      // The hero's own comparison, so the two never disagree.
      _note(
        numbers && usual != null && !capacity.provisional
            ? capacity.score == usual
                  ? 'About your usual of $usual'
                  : '${(capacity.score - usual).abs()} '
                        '${capacity.score < usual ? 'below' : 'above'} your '
                        'usual of $usual'
            : capacity.note,
      ),
      const SizedBox(height: 8),
      for (final row in rows)
        BreakdownRowView(row: row, signed: true, state: states?[row]),
      if (capacity.bodyNote case final note?) ...[
        const SizedBox(height: 8),
        _note(note),
      ],
    ];
  }
}

/// [CapacityScreen]'s earlier mornings, from the saved scores.
Widget capacityHistory(ServerCapacity? capacity) =>
    ScoreHistory(kind: ScoreHistoryKind.capacity, usual: capacity?.usual);
