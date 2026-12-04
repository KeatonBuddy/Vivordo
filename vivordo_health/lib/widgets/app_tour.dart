import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../theme/vivordo_theme.dart';
import 'vivordo_robot.dart';

/// Each screen's tour runs once, the first time that screen is shown. The
/// user document keeps `tours: {screen: version}`; bump this to run them all
/// again.
const kTourVersion = 2;

/// Whether [screen]'s tour still needs to run for these saved versions.
bool needsTour(Map<String, dynamic>? seenTours, String screen) =>
    ((seenTours?[screen] as num?) ?? 0) < kTourVersion;

DocumentReference<Map<String, dynamic>>? get _userRef {
  final uid = FirebaseAuth.instance.currentUser?.uid;
  if (uid == null) return null;
  return FirebaseFirestore.instance.collection('users').doc(uid);
}

Future<void> markTourSeen(String screen) async => _userRef?.set({
  'tours': {screen: kTourVersion},
  'updatedAt': FieldValue.serverTimestamp(),
}, SetOptions(merge: true));

/// The saved tours, read again when the app started without them; null
/// when they still can't be read, so no tour starts rather than rerunning
/// tours already seen.
Future<Map<String, dynamic>?> loadSeenTours() async {
  try {
    final data = (await _userRef?.get())?.data();
    return {...?(data?['tours'] as Map?)?.cast<String, dynamic>()};
  } catch (_) {
    return null;
  }
}

/// Forgets every tour, so each runs again on its next visit.
Future<void> resetTours() async => _userRef?.set({
  'tours': FieldValue.delete(),
  'updatedAt': FieldValue.serverTimestamp(),
}, SetOptions(merge: true));

class TourStep {
  const TourStep(this.title, this.text, {this.tab, this.target, this.crop});

  /// A few words naming what the step shows.
  final String title;
  final String text;

  /// Tab to switch to before this step.
  final int? tab;

  /// Widget the step spotlights.
  final GlobalKey? target;

  /// Narrows the spotlight to part of [target].
  final Rect Function(Rect target)? crop;
}

/// Vivordo AI walks through the live app, one thing per step: the page
/// scrolls the thing into view, a soft spotlight lights it, and a frosted
/// card beside it says what it is, with the robot perched on the card's top
/// edge. Everything under it is dimmed and inert; tapping the spotlight or
/// Continue moves on.
class AppTour extends StatefulWidget {
  const AppTour({
    super.key,
    required this.steps,
    required this.onSelectTab,
    required this.onFinished,
    this.onStepChanged,
  });
  final List<TourStep> steps;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onFinished;

  /// Reports each step's index as it starts.
  final ValueChanged<int>? onStepChanged;

  /// Set from Settings to run the tour again; main navigation listens.
  static final replayRequested = ValueNotifier<bool>(false);

  @override
  State<AppTour> createState() => _AppTourState();
}

class _AppTourState extends State<AppTour> {
  static const _robotHeight = 84.0;

  /// How far the perched robot stands above the card's top edge.
  static const _perch = 58.0;
  static const _gap = 20.0;
  static const _spring = Cubic(.22, 1, .36, 1);

  Rect? _hole;
  int _index = -1;
  bool _leaving = false;
  // The card's top is [_anchor] less [_fraction] of its height: 0 hangs it
  // below the line, 1 stands it on the line.
  double _anchor = 0;
  double _fraction = 1;

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);
  Duration get _motion =>
      _reduceMotion ? Duration.zero : const Duration(milliseconds: 700);
  TourStep? get _step =>
      _index >= 0 && _index < widget.steps.length ? widget.steps[_index] : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _go(0);
    });
  }

  Rect? _rectOf(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject() as RenderBox?;
    final self = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || self == null) return null;
    final topLeft = self.globalToLocal(box.localToGlobal(Offset.zero));
    return topLeft & box.size;
  }

  Future<void> _go(int index) async {
    if (index >= widget.steps.length) return _leave();
    final step = widget.steps[index];
    widget.onStepChanged?.call(index);
    if (step.tab != null) widget.onSelectTab(step.tab!);
    // Let the tab switch lay out before measuring its widgets.
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top + 8;
    final bottom = size.height - math.max(padding.bottom, 12);
    // Rough card height with the robot on it, from the line count.
    final needed =
        _perch +
        MediaQuery.textScalerOf(context).scale(1) *
            (130 + 22 * (step.text.length / 38).ceil());

    // A target further down the screen scrolls into view first. A tall one
    // goes to the top, so as much of it as possible stays uncovered.
    final targetContext = step.target?.currentContext;
    final targetBox = targetContext?.findRenderObject() as RenderBox?;
    final tall =
        targetBox != null &&
        targetBox.hasSize &&
        targetBox.size.height > bottom - top - needed - _gap * 2;
    if (targetContext != null && targetContext.mounted) {
      await Scrollable.ensureVisible(
        targetContext,
        alignment: tall ? 0 : .2,
        duration: _reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 450),
        curve: Curves.easeInOutCubic,
      );
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }

    var target = _rectOf(step.target);
    if (target != null && step.crop != null) target = step.crop!(target);
    // Nothing is lit under the status bar and a collapsed title bar.
    target = target?.intersect(
      Rect.fromLTRB(0, padding.top + 52, size.width, size.height),
    );
    // A target scrolled off screen gets no spotlight; the card just talks.
    if (target != null && (target.width <= 0 || target.height <= 0)) {
      target = null;
    }

    double anchor;
    double fraction;
    if (target == null) {
      anchor = size.height * .8;
      fraction = 1;
    } else if (bottom - target.bottom - _gap >= needed) {
      anchor = target.bottom + _gap + _perch;
      fraction = 0;
    } else {
      // Above when there's room; otherwise over the target's lower part.
      anchor = target.top - top - _gap >= needed ? target.top - _gap : bottom;
      fraction = 1;
    }
    setState(() {
      _index = index;
      _hole = target;
      _anchor = anchor;
      _fraction = fraction;
    });
  }

  void _next() {
    if (!_leaving) _go(_index + 1);
  }

  Future<void> _leave() async {
    if (_leaving) return;
    setState(() => _leaving = true);
    if (!_reduceMotion) {
      await Future<void>.delayed(const Duration(milliseconds: 260));
    }
    if (mounted) widget.onFinished();
  }

  @override
  Widget build(BuildContext context) {
    final step = _step;
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final hole =
        _hole ??
        Rect.fromCenter(
          center: Offset(size.width / 2, _anchor),
          width: 0,
          height: 0,
        );
    // The tour is modal: VoiceOver stays in it, not on the screen beneath.
    return BlockSemantics(
      child: AnimatedOpacity(
        opacity: step == null || _leaving ? 0 : 1,
        duration: _reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 260),
        curve: Curves.easeOut,
        child: Stack(
          children: [
            Positioned.fill(
              child: TweenAnimationBuilder<Rect?>(
                tween: RectTween(end: hole),
                duration: _motion,
                curve: _spring,
                builder: (context, hole, _) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (details) {
                    if (hole != null && hole.contains(details.localPosition)) {
                      _next();
                    }
                  },
                  child: CustomPaint(painter: _ScrimPainter(hole ?? Rect.zero)),
                ),
              ),
            ),
            if (step != null)
              Positioned.fill(
                child: TweenAnimationBuilder<Offset>(
                  tween: Tween(end: Offset(_fraction, _anchor)),
                  duration: _motion,
                  curve: _spring,
                  builder: (context, at, child) => CustomSingleChildLayout(
                    delegate: _CardLayout(
                      fraction: at.dx,
                      anchor: at.dy,
                      top: padding.top + 8 + _perch,
                      bottom: size.height - math.max(padding.bottom, 12),
                    ),
                    child: child,
                  ),
                  child: _card(context, step),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _card(BuildContext context, TourStep step) {
    final colors = context.vivordoColors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final count = widget.steps.length;
    final last = _index == count - 1;
    final quick = _reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 300);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: const [
              BoxShadow(
                color: Color(0x47140E3C),
                blurRadius: 50,
                offset: Offset(0, 18),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
              child: Container(
                decoration: BoxDecoration(
                  color: colors.card.withValues(alpha: .88),
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                    color: dark
                        ? colors.border
                        : Colors.white.withValues(alpha: .7),
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: AnimatedSwitcher(
                        duration: quick,
                        layoutBuilder: (current, previous) => Stack(
                          alignment: Alignment.topLeft,
                          children: [...previous, ?current],
                        ),
                        child: Column(
                          key: ValueKey(_index),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              step.title,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -.2,
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              step.text,
                              style: TextStyle(
                                fontSize: 15,
                                height: 1.45,
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            label: 'Step ${_index + 1} of $count',
                            child: Row(
                              children: [
                                for (var i = 0; i < count; i++)
                                  AnimatedContainer(
                                    duration: quick,
                                    curve: Curves.easeOutCubic,
                                    margin: const EdgeInsets.only(right: 5),
                                    width: i == _index ? 20 : 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: i == _index
                                          ? VivordoTheme.brand
                                          : colors.textSecondary.withValues(
                                              alpha: .3,
                                            ),
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (!last)
                          TextButton(
                            onPressed: _leave,
                            style: TextButton.styleFrom(
                              foregroundColor: colors.textSecondary,
                              minimumSize: const Size(44, 44),
                              textStyle: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            child: const Text('Skip'),
                          ),
                        FilledButton(
                          onPressed: _next,
                          style: FilledButton.styleFrom(
                            backgroundColor: VivordoTheme.brand,
                            minimumSize: const Size(44, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 22),
                            shape: const StadiumBorder(),
                            textStyle: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          child: Text(last ? 'Done' : 'Continue'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        // The robot stands on the card's top edge and changes side each
        // step, leaning the way it came from.
        Positioned(
          left: 20,
          right: 20,
          top: -_perch,
          height: _robotHeight,
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: AnimatedAlign(
                alignment: _index == 0
                    ? Alignment.center
                    : _index.isOdd
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                duration: _motion,
                curve: _spring,
                child: AnimatedRotation(
                  turns: _index == 0
                      ? 0
                      : _index.isOdd
                      ? -.02
                      : .02,
                  duration: _motion,
                  curve: _spring,
                  child: VivordoRobotRig(
                    size: _robotHeight,
                    pose: _index == 0
                        ? RobotPose.wave
                        : last
                        ? RobotPose.celebrate
                        : RobotPose.idle,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Puts the card's top at [anchor] less [fraction] of its height, kept
/// between [top] and [bottom]; at most 440 wide and centred.
class _CardLayout extends SingleChildLayoutDelegate {
  const _CardLayout({
    required this.fraction,
    required this.anchor,
    required this.top,
    required this.bottom,
  });
  final double fraction, anchor, top, bottom;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: math.min(constraints.maxWidth - 32, 440));

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (size.width - childSize.width) / 2,
    (anchor - fraction * childSize.height).clamp(
      top,
      math.max(top, bottom - childSize.height),
    ),
  );

  @override
  bool shouldRelayout(_CardLayout old) =>
      old.fraction != fraction ||
      old.anchor != anchor ||
      old.top != top ||
      old.bottom != bottom;
}

class _ScrimPainter extends CustomPainter {
  const _ScrimPainter(this.hole);
  final Rect hole;

  @override
  void paint(Canvas canvas, Size size) {
    // No target: the whole screen dims.
    final spot = hole.isEmpty ? Rect.zero : hole.inflate(8);
    final scrim = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()
        ..addRRect(RRect.fromRectAndRadius(spot, const Radius.circular(26))),
    );
    canvas.drawPath(scrim, Paint()..color = const Color(0x850E0C20));
  }

  @override
  bool shouldRepaint(_ScrimPainter old) => old.hole != hole;
}
