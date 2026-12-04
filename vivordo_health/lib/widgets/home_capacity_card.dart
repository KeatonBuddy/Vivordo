import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../src/utils/day_effort.dart';
import '../src/utils/server_capacity.dart';
import '../theme/vivordo_theme.dart';
import 'daily_brief_card.dart';
import 'whoop_source_badge.dart';

/// One of the three readings along the bottom of [HomeCapacityCard].
typedef HomeVital = ({
  IconData icon,
  Color color,
  String? value,
  String label,
  VoidCallback onTap,
});

/// This morning's Capacity against your usual, under the card's headline.
/// Within 3 points reads as your usual, as on the Capacity sheet.
String capacityStartedLine(int morning, double? usual) {
  if (usual == null) return 'Started at $morning';
  final diff = morning - usual.round();
  return diff.abs() < 3
      ? 'Started at $morning, about your usual'
      : 'Started at $morning, ${diff.abs()} '
            '${diff > 0 ? 'above' : 'below'} your usual';
}

/// The Capacity purple, top left to bottom right (stops 0, .58, 1).
List<Color> capacityGradient(bool light) => light
    ? const [Color(0xFF8D78F4), Color(0xFF7664DC), Color(0xFF6054BE)]
    : const [Color(0xFF4327EC), Color(0xFF282078), Color(0xFF181445)];

/// Shared between Home's card and the Capacity screen, so the card grows
/// into the screen: the ring and the headline travel with it.
const capacityRingHero = 'capacity-ring';
const capacityHeadlineHero = 'capacity-headline';

/// A [Hero] that flies in a straight line and keeps its text style.
Widget capacityHero(String tag, Widget child) => Hero(
  tag: tag,
  createRectTween: (begin, end) => RectTween(begin: begin, end: end),
  // Both ways it's the screen's version that flies: it scales with its
  // box, where the card's is a fixed size.
  flightShuttleBuilder: (_, _, direction, from, to) =>
      ((direction == HeroFlightDirection.push ? to : from).widget as Hero)
          .child,
  child: Material(type: MaterialType.transparency, child: child),
);

/// The Capacity purple behind [child]: Home's rounded card ([card]) or the
/// top of the Capacity screen, morphing from one to the other in flight.
class CapacityBackdrop extends StatelessWidget {
  const CapacityBackdrop({super.key, required this.card, required this.child});

  final bool card;
  final Widget child;

  /// [t]: 0 is the card, 1 the screen.
  static Widget _box(BuildContext context, double t) {
    final light = Theme.of(context).brightness == Brightness.light;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.lerp(Alignment.topLeft, Alignment.topCenter, t)!,
          end: Alignment.lerp(
            Alignment.bottomRight,
            Alignment.bottomCenter,
            t,
          )!,
          colors: capacityGradient(light),
          stops: const [0, 0.58, 1],
        ),
        borderRadius: BorderRadius.lerp(
          BorderRadius.circular(20),
          const BorderRadius.vertical(bottom: Radius.circular(28)),
          t,
        ),
        border: t == 0
            ? Border.all(
                color: light
                    ? const Color(0xFFA99AF7)
                    : const Color(0xFF6253EF),
              )
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: Hero(
          tag: 'capacity-backdrop',
          createRectTween: (begin, end) => RectTween(begin: begin, end: end),
          flightShuttleBuilder: (context, animation, _, _, _) =>
              AnimatedBuilder(
                animation: animation,
                builder: (context, _) => _box(context, animation.value),
              ),
          child: _box(context, card ? 0 : 1),
        ),
      ),
      child,
    ],
  );
}

/// Home's hero: what's left of today's Capacity, what shaped it, and last
/// night's sleep, heart rate and steps. The arrow opens the rest of the day
/// (how it steps down as the plan happens) and the last week's mornings.
class HomeCapacityCard extends StatefulWidget {
  const HomeCapacityCard({
    super.key,
    required this.capacity,
    required this.live,
    required this.loading,
    required this.vitals,
    required this.onInfoTap,
    this.path = const [],
    this.mornings = const [],
    this.evening = false,
    this.vitalsKey,
    this.showWhoopBadge = false,
    this.showNumbers = true,
  });

  /// This morning's Capacity from the server; null until it has one.
  final ServerCapacity? capacity;

  /// Capacity as it stands now; null until today's plan has loaded.
  final CapacityLeft? live;

  /// [capacityLeftPath]: now, then each step down still booked today.
  final List<({DateTime at, double left})> path;

  /// The last week's morning Capacity, oldest first, today included.
  final List<({DateTime day, int score})> mornings;
  final bool loading;

  /// Past the end-of-day time with nothing timed left.
  final bool evening;
  final List<HomeVital> vitals;
  final Key? vitalsKey;
  final VoidCallback onInfoTap;
  final bool showWhoopBadge;

  /// Off in words mode: states instead of scores.
  final bool showNumbers;

  @override
  State<HomeCapacityCard> createState() => _HomeCapacityCardState();
}

class _HomeCapacityCardState extends State<HomeCapacityCard> {
  static const _pale = Color(0xFFDCD6FF);
  static const _label = Color(0xD9FFFFFF);
  var _open = false;

  bool get _canExpand => widget.live != null || widget.mornings.length > 1;

  Duration _duration(int ms) => MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : Duration(milliseconds: ms);

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: CapacityBackdrop(
        card: true,
        child: Container(
          width: double.infinity,
          // The header's 44 pt targets take 10 pt from the padding above.
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(),
              Row(
                children: [
                  if (widget.showNumbers) ...[
                    _ring(),
                    const SizedBox(width: 14),
                  ],
                  Expanded(child: _summary()),
                ],
              ),
              if (_shaped case final shaped when shaped.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [for (final s in shaped) _chip(s)],
                ),
              ],
              AnimatedSize(
                duration: _duration(320),
                curve: Curves.easeInOutCubic,
                alignment: Alignment.topCenter,
                child: _open && _canExpand
                    ? _details()
                    : const SizedBox(width: double.infinity),
              ),
              const SizedBox(height: 12),
              KeyedSubtree(key: widget.vitalsKey, child: _vitals()),
            ],
          ),
        ),
      ),
    );
  }

  /// What the server used this morning. Sleep is left to the row below.
  List<String> get _shaped => [
    for (final input in widget.capacity?.inputs ?? const <String>[])
      if (!input.startsWith('Sleep ')) input,
  ];

  Widget _iconButton({
    required String label,
    required VoidCallback onTap,
    required Widget child,
  }) => Semantics(
    button: true,
    label: label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox.square(dimension: 44, child: Center(child: child)),
    ),
  );

  Widget _header() => Row(
    children: [
      const Text(
        'Capacity',
        style: TextStyle(
          color: _label,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
      const Spacer(),
      // The dark badge keeps the white WHOOP mark legible on the gradient.
      if (widget.showWhoopBadge)
        Theme(
          data: VivordoTheme.dark,
          child: const WhoopSourceBadge(compact: true),
        ),
      if (_canExpand)
        _iconButton(
          label: _open ? 'Show less' : 'Show the rest of today',
          onTap: () => setState(() => _open = !_open),
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: .16),
              shape: BoxShape.circle,
            ),
            child: AnimatedRotation(
              turns: _open ? .5 : 0,
              duration: _duration(320),
              curve: Curves.easeInOutCubic,
              child: const Icon(
                CupertinoIcons.chevron_down,
                color: Colors.white,
                size: 14,
              ),
            ),
          ),
        ),
      _iconButton(
        label: 'About Capacity',
        onTap: widget.onInfoTap,
        child: const Icon(CupertinoIcons.info, color: _pale, size: 18),
      ),
    ],
  );

  Widget _ring() {
    final live = widget.live;
    final morning = live?.morning ?? widget.capacity?.score;
    Widget ring(double left) => SizedBox.square(
      dimension: 84,
      child: capacityHero(
        capacityRingHero,
        CustomPaint(
          painter: CapacityRingPainter(
            morning: (morning ?? 0).toDouble(),
            left: left,
            booked: live?.booked ?? 0,
          ),
          child: Padding(
            // Keeps the text inside the ring at large text sizes.
            padding: const EdgeInsets.all(14),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: widget.loading && morning == null
                  ? const CupertinoActivityIndicator(color: Colors.white)
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          morning == null ? '--' : '${left.round()}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            height: 1,
                            fontWeight: FontWeight.w800,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          live == null ? 'today' : 'left',
                          style: const TextStyle(
                            color: _label,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
    final target = math.max(0.0, live?.left ?? (morning ?? 0).toDouble());
    return Semantics(
      label: morning == null
          ? 'Capacity, no score yet'
          : live == null
          ? 'Capacity $morning today'
          : 'Capacity: ${target.round()} left, started today at $morning',
      child: ExcludeSemantics(
        // Glides when Effort or the plan moves it.
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: target),
          duration: _duration(450),
          curve: Curves.easeOutCubic,
          builder: (context, shown, _) => ring(shown),
        ),
      ),
    );
  }

  Widget _summary() {
    final capacity = widget.capacity;
    final live = widget.live;
    final morning = live?.morning ?? capacity?.score;
    final started = briefEnergyState(
      capacity: morning,
      usual: capacity?.usual?.round(),
      recovering: capacity?.bigDay != null,
    );
    final (headline, detail) = morning == null
        ? (
            widget.loading ? 'Loading' : 'No Capacity yet',
            widget.loading
                ? 'Reading this morning’s Capacity.'
                : 'It appears once last night’s sleep or your check-in is '
                      'in.',
          )
        : (
            live == null
                ? started.word
                : widget.evening
                ? 'Day wrapped up'
                : capacityLeftWords(live).word,
            widget.showNumbers
                ? capacityStartedLine(morning, capacity?.usual)
                : 'This morning: ${started.word.toLowerCase()}',
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        capacityHero(
          capacityHeadlineHero,
          Text(
            headline,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          detail,
          style: const TextStyle(color: _pale, fontSize: 12, height: 1.3),
        ),
      ],
    );
  }

  Widget _chip(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
    ),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  static const _small = TextStyle(color: _pale, fontSize: 12);

  Widget _details() {
    final live = widget.live;
    final mornings = widget.mornings;
    final tonight = live?.byTonight.round() ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (live != null) ...[
            Semantics(
              label: widget.showNumbers
                  ? 'Rest of today: ${live.booked.round()} booked, '
                        '${tonight < 0 ? '${-tonight} over what\'s left' : '$tonight free by tonight'}, '
                        '${live.spent.round()} spent.'
                  : 'Rest of today: ${capacityLeftWords(live).word}.',
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Draws itself left to right as the card opens.
                    TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: _duration(1100),
                      curve: Curves.easeInOutCubic,
                      builder: (context, progress, _) => SizedBox(
                        height: 64,
                        width: double.infinity,
                        child: CustomPaint(
                          painter: CapacityDayCurvePainter(
                            live: live,
                            path: widget.path,
                            progress: progress,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('This morning', style: _small),
                        if (widget.showNumbers)
                          Flexible(
                            child: Text(
                              tonight < 0
                                  ? '${live.booked.round()} booked · '
                                        '${-tonight} over'
                                  : '${live.booked.round()} booked · '
                                        '$tonight free by tonight',
                              textAlign: TextAlign.end,
                              style: _small,
                            ),
                          )
                        else
                          const Text('Tonight', style: _small),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (mornings.length > 1) ...[
            if (live != null) const SizedBox(height: 14),
            const Text(
              'Your last mornings',
              style: TextStyle(
                color: _label,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final (i, m) in mornings.indexed)
                  Expanded(child: _morning(m, i == mornings.length - 1)),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _morning(({DateTime day, int score}) m, bool today) {
    const days = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    final color = Colors.white.withValues(alpha: today ? 1 : .45);
    return Semantics(
      label:
          '${today ? 'Today' : days[m.day.weekday - 1]}'
          '${widget.showNumbers ? ' ${m.score}' : ''}',
      child: ExcludeSemantics(
        child: Column(
          children: [
            if (widget.showNumbers)
              Text(
                '${m.score}',
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            const SizedBox(height: 3),
            Container(
              width: 18,
              height: 6 + 34 * m.score.clamp(0, 100) / 100,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(5),
              ),
            ),
            const SizedBox(height: 4),
            Text(days[m.day.weekday - 1], style: _small.copyWith(fontSize: 11)),
          ],
        ),
      ),
    );
  }

  Widget _vitals() => Container(
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(14),
    ),
    // Three columns: past this size the labels would only truncate.
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.25,
      child: Row(
        children: [
          for (final v in widget.vitals)
            Expanded(
              child: Semantics(
                button: true,
                label: '${v.label}, ${v.value ?? 'No data'}',
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: v.onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Icon(v.icon, color: v.color, size: 17),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  v.value ?? '--',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              Text(
                                v.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: _small.copyWith(fontSize: 11),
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
        ],
      ),
    ),
  );
}

/// Today's Capacity from this morning to tonight: a line down to now for
/// what's been spent, then a paler step at each hour still booked, ending
/// at what's free by tonight.
class CapacityDayCurvePainter extends CustomPainter {
  const CapacityDayCurvePainter({
    required this.live,
    required this.path,
    required this.progress,
    this.color = Colors.white,
  });

  /// White on the Capacity purple; the brand colour on a plain card.
  final Color color;
  final CapacityLeft live;
  final List<({DateTime at, double left})> path;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (path.isEmpty) return;
    final now = path.first.at;
    final day = DateTime(now.year, now.month, now.day);
    // 6 AM (or now, before then) to midnight.
    final six = day.add(const Duration(hours: 6));
    final start = now.isBefore(six) ? now : six;
    final span = day.add(const Duration(days: 1)).difference(start).inMinutes;
    final top = math.max(live.morning.toDouble(), live.left);
    if (span <= 0 || top <= 0) return;
    double x(DateTime t) =>
        t.difference(start).inMinutes.clamp(0, span) / span * size.width;
    // Where the day ends once everything booked has happened. The scale
    // starts at half the lowest point, so a light day isn't a flat line.
    final end = math.max(0.0, live.byTonight);
    final floor =
        [end, live.left, for (final p in path) p.left].reduce(math.min) / 2;
    // 4 pt of room so the stroke and the dot aren't clipped.
    double y(double v) =>
        4 +
        (1 - (v.clamp(floor, top) - floor) / (top - floor)) * (size.height - 8);
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width * progress, size.height));
    Paint line(double alpha) => Paint()
      ..color = color.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawLine(
      Offset(0, size.height - 1),
      Offset(size.width, size.height - 1),
      Paint()..color = color.withValues(alpha: .18),
    );
    final here = Offset(x(now), y(live.left));
    canvas.drawLine(Offset(0, y(live.morning.toDouble())), here, line(1));
    final ahead = Path()..moveTo(here.dx, here.dy);
    var level = live.left;
    for (final p in path.skip(1)) {
      ahead
        ..lineTo(x(p.at), y(level))
        ..lineTo(x(p.at), y(p.left));
      level = p.left;
    }
    // Untimed priorities have no hour: they come off by the end of the day.
    ahead.lineTo(size.width, y(end));
    canvas.drawPath(ahead, line(.5));
    canvas.drawCircle(here, 4.5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(CapacityDayCurvePainter old) =>
      old.progress != progress ||
      old.live != live ||
      old.path != path ||
      old.color != color;
}
