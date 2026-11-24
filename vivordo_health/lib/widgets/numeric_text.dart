import 'package:flutter/material.dart';

/// A number that changes the way iOS's do: the old value slips out as the
/// new one comes up into its place. The first value shows as is, and with
/// Reduce Motion a change just swaps.
class NumericText extends StatelessWidget {
  const NumericText(
    this.value, {
    super.key,
    this.style,
    this.alignment = Alignment.centerLeft,
  });

  final String value;
  final TextStyle? style;

  /// Where a narrower or wider value sits while the two overlap.
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 280),
    switchInCurve: Curves.easeOutCubic,
    switchOutCurve: Curves.easeInCubic,
    layoutBuilder: (current, previous) =>
        Stack(alignment: alignment, children: [...previous, ?current]),
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, .35),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    ),
    child: Text(
      value,
      key: ValueKey(value),
      maxLines: 1,
      // Digits of one width, so the rest of the number doesn't shift.
      style: (style ?? const TextStyle()).copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}
