import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:vivordo_health/src/services/open_streak_service.dart';
import 'package:vivordo_health/theme/vivordo_theme.dart';

/// Shows the popup for reaching [days] days in a row.
Future<void> showStreakMilestone(BuildContext context, int days) =>
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Day streak',
      barrierColor: Colors.black.withValues(alpha: .82),
      transitionDuration: const Duration(milliseconds: 250),
      // The card runs its own entrance; the route only fades the barrier.
      pageBuilder: (dialogContext, _, _) => StreakMilestoneDialog(
        days: days,
        onDismiss: () => Navigator.of(dialogContext).pop(),
      ),
    );

/// Title and line for each milestone.
(String, String) streakMilestoneCopy(int days) => switch (days) {
  3 => ('3 in a row', "You've checked in on your energy three days running."),
  7 => (
    'A full week',
    'Seven days of checking in. That is how the habit starts.',
  ),
  14 => (
    'Two weeks',
    'Fourteen days in a row. Checking in is part of your day now.',
  ),
  30 => (
    'A month of check-ins',
    "30 days in a row looking after your energy. That's a real habit.",
  ),
  60 => ('Two months', "Sixty days of checking in on how you're really doing."),
  100 => (
    '100 days',
    'A hundred days in a row. Thanks for making Vivordo part of your day.',
  ),
  180 => ('Half a year', 'Six months of checking in, every day.'),
  365 => (
    'A whole year',
    'Every day for a year. That is something to be proud of.',
  ),
  _ => (
    '${days ~/ 365} years',
    '${days ~/ 365} years of checking in every day. Thank you.',
  ),
};

/// 0→1 progress of [t] through [start, end] ms, through [curve].
double _p(double t, double start, double end, [Curve curve = Curves.linear]) =>
    curve.transform(((t - start) / (end - start)).clamp(0.0, 1.0));

/// Fades and lifts [child] in over [start, start + 320] ms.
Widget _rise(double t, double start, Widget child) {
  final p = _p(t, start, start + 320, Curves.easeOutCubic);
  return Opacity(
    opacity: p,
    child: Transform.translate(offset: Offset(0, 14 * (1 - p)), child: child),
  );
}

// Timeline, in ms from opening.
const _countStart = 380.0;
const _land = 1250.0;
const _ticksStart = 1500.0;
const _tickGap = 110.0;
const _settled = 3000.0;

/// The card plays as one timeline: it scales in, the number counts up as the
/// ring draws, lands with a bump and sparkles, then the text, the last seven
/// days ticking in, and the button. Sparkles and today's tick keep a slow
/// pulse after. With reduced motion it opens settled and still.
class StreakMilestoneDialog extends StatefulWidget {
  const StreakMilestoneDialog({
    required this.days,
    required this.onDismiss,
    super.key,
  });

  final int days;
  final VoidCallback onDismiss;

  @override
  State<StreakMilestoneDialog> createState() => _StreakMilestoneDialogState();
}

class _StreakMilestoneDialogState extends State<StreakMilestoneDialog>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  double _t = 0;
  bool _still = false;

  /// Moments that get a haptic: the number landing, then each tick.
  late final List<double> _haptics = [
    _land,
    for (var i = 0; i < math.min(widget.days, 7); i++)
      _ticksStart + i * _tickGap + 150,
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _ticker.stop();
      _t = _settled;
    } else if (!_ticker.isActive) {
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final t = elapsed.inMicroseconds / 1000;
    while (_haptics.isNotEmpty && t >= _haptics.first) {
      _haptics.first == _land
          ? HapticFeedback.mediumImpact()
          : HapticFeedback.selectionClick();
      _haptics.removeAt(0);
    }
    setState(() => _t = t);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    final colors = context.vivordoColors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accentText = dark ? const Color(0xFFB7A4FF) : const Color(0xFF5B42F3);
    final (title, body) = streakMilestoneCopy(widget.days);
    final cardIn = _p(t, 0, 420, Curves.easeOutBack);
    return Opacity(
      opacity: _p(t, 0, 220),
      child: Transform.scale(
        scale: .86 + .14 * cardIn,
        child: Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 22,
            vertical: 30,
          ),
          backgroundColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 430),
            child: Container(
              decoration: BoxDecoration(
                color: colors.card,
                borderRadius: BorderRadius.circular(34),
                border: Border.all(color: const Color(0xFF8B70F6), width: 2),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x665F45E8),
                    blurRadius: 34,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 26),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Opacity(
                      opacity: _p(t, 200, 500),
                      child: Row(
                        children: [
                          const Spacer(),
                          Text(
                            'Day streak',
                            style: TextStyle(
                              color: accentText,
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: IconButton.filled(
                                tooltip: 'Close',
                                onPressed: widget.onDismiss,
                                style: IconButton.styleFrom(
                                  backgroundColor: colors.cardMuted,
                                  side: BorderSide(color: colors.border),
                                ),
                                icon: Icon(
                                  CupertinoIcons.xmark,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Semantics(
                      label: '${widget.days} days in a row',
                      excludeSemantics: true,
                      child: _Badge(days: widget.days, t: t, still: _still),
                    ),
                    const SizedBox(height: 20),
                    _rise(
                      t,
                      1000,
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 34,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -.7,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    _rise(
                      t,
                      1100,
                      Text(
                        body,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 17,
                          height: 1.35,
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    _rise(
                      t,
                      1250,
                      ExcludeSemantics(
                        child: _WeekStrip(
                          days: widget.days,
                          accentText: accentText,
                          t: t,
                          still: _still,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _rise(
                      t,
                      2350,
                      Text(
                        'Next milestone: '
                        '${nextOpenStreakMilestone(widget.days)} days',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    _rise(
                      t,
                      2450,
                      SizedBox(
                        width: double.infinity,
                        height: 54,
                        child: FilledButton(
                          onPressed: widget.onDismiss,
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF6250E8),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                          ),
                          child: const Text(
                            'Continue',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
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
}

class _Badge extends StatelessWidget {
  const _Badge({required this.days, required this.t, required this.still});

  final int days;
  final double t;
  final bool still;

  static const _sparkles = [
    (Alignment(-.92, -.65), Color(0xFFFFCD57), 17.0),
    (Alignment(.86, -.76), Color(0xFF8C72FF), 14.0),
    (Alignment(-.96, .52), Color(0xFF75D6A9), 12.0),
    (Alignment(.98, .48), Color(0xFFFF7668), 13.0),
    (Alignment(-.65, .92), Color(0xFF8C72FF), 11.0),
    (Alignment(.65, .93), Color(0xFFFFCD57), 16.0),
  ];

  @override
  Widget build(BuildContext context) {
    final disc = _p(t, 120, 760, Curves.elasticOut);
    final count = _p(t, _countStart, _land, Curves.easeOutCubic);
    final shown = (days * count).round().clamp(1, days);
    final bump = 1 + .14 * math.sin(_p(t, _land, _land + 300) * math.pi);
    final glow =
        _p(t, _land, _land + 250) * (1 - _p(t, _land + 250, _land + 900));
    return SizedBox(
      width: 230,
      height: 210,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.scale(
            scale: .4 + .6 * disc,
            child: Container(
              width: 178,
              height: 178,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF9C83FF), Color(0xFF5B42F3)],
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0x557A5AF8),
                    blurRadius: 42 + 30 * glow,
                    spreadRadius: 10 + 14 * glow,
                  ),
                ],
              ),
            ),
          ),
          CustomPaint(
            size: const Size(150, 150),
            painter: _RingPainter(
              _p(t, _countStart, _land, Curves.easeInOutCubic),
              opacity: _p(t, 300, 450),
            ),
          ),
          Opacity(
            opacity: _p(t, 300, 480),
            child: Transform.scale(
              scale: bump,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$shown',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: days >= 100 ? 62 : 72,
                      fontWeight: FontWeight.w900,
                      height: 1,
                      letterSpacing: -2,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Text(
                    'DAYS',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
          for (final (i, (to, color, size)) in _sparkles.indexed)
            _sparkle(i, to, color, size),
        ],
      ),
    );
  }

  /// Bursts out from the centre on landing, then twinkles out of phase.
  Widget _sparkle(int i, Alignment to, Color color, double size) {
    final start = _land + i * 45;
    final out = _p(t, start, start + 420, Curves.easeOutBack);
    final twinkle = still || t < start + 420
        ? 1.0
        : .7 + .3 * math.cos((t - start - 420) / 1000 * 2 * math.pi * .9 + i);
    return Align(
      alignment: Alignment.lerp(Alignment.center, to, out)!,
      child: Opacity(
        opacity: _p(t, start, start + 150) * twinkle.clamp(0.0, 1.0),
        child: Transform.rotate(
          angle: (1 - out) * -.8,
          child: Transform.scale(
            scale: out * (.85 + .15 * twinkle),
            child: Icon(CupertinoIcons.sparkles, color: color, size: size),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.progress, {required this.opacity});

  final double progress;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.5);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      rect,
      0,
      2 * math.pi,
      false,
      paint..color = Colors.white.withValues(alpha: .14 * opacity),
    );
    if (progress <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      paint..color = Colors.white.withValues(alpha: .55 * opacity),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.opacity != opacity;
}

/// The last seven days, today on the right: the streak's days tick in left
/// to right, and today keeps a soft pulse.
class _WeekStrip extends StatelessWidget {
  const _WeekStrip({
    required this.days,
    required this.accentText,
    required this.t,
    required this.still,
  });

  final int days;
  final Color accentText;
  final double t;
  final bool still;

  @override
  Widget build(BuildContext context) {
    final colors = context.vivordoColors;
    final today = DateTime.now();
    final firstOn = 7 - math.min(days, 7);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF6D55EA).withValues(alpha: .08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: const Color(0xFF8B70F6).withValues(alpha: .35),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (var i = 0; i < 7; i++)
            Column(
              children: [
                Text(
                  'MTWTFSS'[DateTime(
                        today.year,
                        today.month,
                        today.day - (6 - i),
                      ).weekday -
                      1],
                  style: TextStyle(
                    color: i == 6 ? accentText : colors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                _Dot(
                  on: i >= firstOn,
                  fill: _p(
                    t,
                    _ticksStart + (i - firstOn) * _tickGap,
                    _ticksStart + (i - firstOn) * _tickGap + 300,
                    Curves.easeOutBack,
                  ),
                  pulse: i == 6 && !still && t > 2300
                      ? .5 - .5 * math.cos((t - 2300) / 1300 * 2 * math.pi)
                      : 0,
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.on, required this.fill, required this.pulse});

  final bool on;
  final double fill;
  final double pulse;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 30,
    height: 30,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: context.vivordoColors.border, width: 2),
            boxShadow: pulse > 0
                ? [
                    BoxShadow(
                      color: const Color(0x887A5AF8),
                      blurRadius: 8 + 10 * pulse,
                      spreadRadius: 2 * pulse,
                    ),
                  ]
                : null,
          ),
        ),
        if (on && fill > 0)
          Transform.scale(
            scale: fill,
            child: Container(
              // Fills the dot, covering its empty-day outline.
              width: 30,
              height: 30,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Color(0xFF6250E8),
              ),
              child: const Icon(
                CupertinoIcons.checkmark,
                color: Colors.white,
                size: 16,
              ),
            ),
          ),
      ],
    ),
  );
}
