import 'dart:async';

import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../theme/vivordo_theme.dart';

/// A card growing into the screen it opens, the way Home's Capacity card
/// does: the page behind fades out, the card travels with its icon and
/// number, and the new screen is only drawn once the old one has gone.
///
/// Capacity uses [Hero]s, which need the new screen's widgets in its first
/// frame. The metric screens read their data a moment after opening, so
/// this flies its own copies and looks the destination up on every frame.

/// The parts of a card that travel: one set on the card that was tapped,
/// one on the screen it opens (through [CarryTarget]).
class CarryKeys {
  final card = GlobalKey(), icon = GlobalKey(), number = GlobalKey();
}

enum CarryPart { card, icon, number }

/// Where the page behind has faded out and the new screen starts to draw.
const _oldGone = .45;

/// The last stretch, when the real card takes over from the travelling one.
const carryLanding = Interval(.75, 1);

/// How far a card opening this screen has travelled (0 to 1), or null on a
/// screen opened any other way. For parts that move as the card lands,
/// such as a chart's bars rising to meet it.
Animation<double>? carryProgressOf(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<_CarryScope>()?.animation;

Rect? _rectOf(GlobalKey key) {
  final box = key.currentContext?.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Opens [page] with the card under [from] growing into it. Completes when
/// the screen has gone again, back animation included.
///
/// [icon] and [number] are what travels with the card; [iconInner] sits on
/// the icon and has faded out by halfway. [icon] is scaled as a picture;
/// [iconAt] is instead laid out at each size on the way (0 to 1), for a
/// ring whose stroke should not thicken as it grows.
///
/// The screen is usually still reading its data when the card sets off, so
/// the card heads for where this screen's card landed last time, else where
/// one [like] it did, else [guess], and the data has the flight to arrive.
Future<void> pushCardCarry(
  BuildContext context, {
  required CarryKeys from,
  required Widget page,
  Widget? icon,
  Widget Function(double t)? iconAt,
  Widget? iconInner,
  String? number,
  TextStyle? numberStyle,
  String? like,
  Rect? guess,
}) {
  final navigator = Navigator.of(context);
  final still = MediaQuery.disableAnimationsOf(context);
  // The travelling copies are laid out in the navigator, not the screen.
  final origin = switch (navigator.context.findRenderObject()) {
    final RenderBox box => -box.localToGlobal(Offset.zero),
    _ => Offset.zero,
  };
  final card = _rectOf(from.card)?.shift(origin);
  final route = PageRouteBuilder<void>(
    transitionDuration: Duration(milliseconds: still ? 0 : 460),
    reverseTransitionDuration: Duration(milliseconds: still ? 0 : 360),
    pageBuilder: (context, animation, _) => _CarryHost(
      animation: animation,
      duration: Duration(milliseconds: still ? 0 : 460),
      page: page,
      like: like,
      guess: guess,
      flight: card == null
          ? null
          : (progress, to, numberFont, unitStyle) => _CarryFlight(
              animation: progress,
              origin: origin,
              card: card,
              icon: _rectOf(from.icon)?.shift(origin),
              number: _rectOf(from.number)?.shift(origin),
              to: to,
              numberFont: numberFont,
              unitStyle: unitStyle,
              iconChild: icon,
              iconAt: iconAt,
              iconInner: iconInner,
              numberText: number,
              numberStyle: numberStyle,
            ),
    ),
  );
  navigator.push(route);
  // route.completed is a frame late: the caller would show its card one
  // frame after the travelling one has gone.
  final home = Completer<void>();
  void done() => home.isCompleted ? null : home.complete();
  route.animation?.addStatusListener((status) {
    if (status == AnimationStatus.dismissed) done();
  });
  route.completed.whenComplete(done);
  return home.future;
}

/// The opened screen with the travelling card over it.
///
/// The page behind fades with the route, but the card only sets off once
/// the screen has laid its own card out: a screen still reading its data
/// has nowhere for it to land yet.
class _CarryHost extends StatefulWidget {
  const _CarryHost({
    required this.animation,
    required this.duration,
    required this.page,
    required this.flight,
    this.like,
    this.guess,
  });

  final Animation<double> animation;
  final Duration duration;
  final Widget page;
  final String? like;
  final Rect? guess;
  final Widget Function(
    Animation<double> progress,
    Rect? Function(CarryPart part) to,
    double? Function() numberFont,
    TextStyle? Function() unitStyle,
  )?
  flight;

  @override
  State<_CarryHost> createState() => _CarryHostState();
}

class _CarryHostState extends State<_CarryHost> with TickerProviderStateMixin {
  final _to = CarryKeys();
  late final _fly = AnimationController(vsync: this, duration: widget.duration);
  // Out, the card follows its own clock; back, the route's.
  late final _progress = AnimationMin<double>(widget.animation, _fly);
  // A screen with nothing to show still has to appear.
  late final _giveUp = Timer(const Duration(seconds: 2), _go);
  var _arrived = false;
  // The words the card didn't bring with it, written in as it lands.
  late final _write = AnimationController(
    vsync: this,
    duration: widget.duration * 1.2,
  );

  /// Starts a little before the landing, so the number the travelling copy
  /// hands over is already uncovered.
  void _maybeWrite() {
    if (_arrived && _fly.value >= .6 && _write.value == 0) _write.forward();
  }

  /// Where each kind of screen's parts sat the last time a card landed on
  /// it. A screen opened again is still reading its data, but its card can
  /// already head for the same place and wait there.
  static final _landed = <Object, Map<CarryPart, Rect>>{};

  late final Map<CarryPart, Rect>? _known =
      _landed[widget.page.runtimeType] ??
      _landed[widget.like] ??
      (widget.guess == null ? null : {CarryPart.card: widget.guess!});

  Rect? _live(CarryPart part) => _rectOf(switch (part) {
    CarryPart.card => _to.card,
    CarryPart.icon => _to.icon,
    CarryPart.number => _to.number,
  });

  /// The size the screen writes its number in, as last seen.
  static final _fonts = <Object, double>{};

  double? _font() =>
      switch (_to.number.currentContext?.findRenderObject()) {
        final RenderParagraph text => text.text.style?.fontSize,
        _ => null,
      } ??
      _fonts[widget.page.runtimeType] ??
      _fonts[widget.like];

  /// How the screen writes the unit after its number ("55" then " ms"),
  /// as last seen.
  static final _units = <Object, TextStyle>{};

  TextStyle? _unit() =>
      switch (_to.number.currentContext?.findRenderObject()) {
        // Text.rich wraps the span it is given in one of its own.
        RenderParagraph(
          text: TextSpan(children: [TextSpan(children: [..., final unit])]),
        ) =>
          unit.style,
        _ => null,
      } ??
      _units[widget.page.runtimeType] ??
      _units[widget.like];

  Rect? _target(CarryPart part) => _live(part) ?? _known?[part];

  @override
  void initState() {
    super.initState();
    _giveUp;
    _fly.addListener(_maybeWrite);
    _fly.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      // A soft tap as the card lands, as Capacity's does.
      HapticFeedback.lightImpact();
      if (_live(CarryPart.card) == null) return;
      final here = {for (final part in CarryPart.values) part: ?_live(part)};
      _landed[widget.page.runtimeType] = here;
      if (widget.like case final like?) _landed[like] = here;
      if (_font() case final font?) {
        _fonts[widget.page.runtimeType] = font;
        if (widget.like case final like?) _fonts[like] = font;
      }
      if (_unit() case final unit?) {
        _units[widget.page.runtimeType] = unit;
        if (widget.like case final like?) _units[like] = unit;
      }
    });
    // Up to where the screen's own card takes over.
    if (_known != null) _fly.animateTo(carryLanding.begin);
  }

  void _go() {
    if (!mounted || _arrived) return;
    _arrived = true;
    _fly.forward();
    _maybeWrite();
  }

  @override
  void dispose() {
    _giveUp.cancel();
    _fly.dispose();
    _write.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _CarryScope(
    keys: _to,
    animation: _progress,
    written: _write,
    onCard: _go,
    child: Stack(
      children: [
        Positioned.fill(
          child: FadeTransition(
            opacity: widget.animation.drive(
              CurveTween(
                curve: const Interval(0, _oldGone, curve: Curves.easeOut),
              ),
            ),
            child: ColoredBox(color: context.vivordoColors.page),
          ),
        ),
        FadeTransition(
          opacity: _progress.drive(
            CurveTween(
              curve: const Interval(_oldGone, 1, curve: Curves.easeOut),
            ),
          ),
          child: widget.page,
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
        ?widget.flight?.call(_progress, _target, _font, _unit),
      ],
    ),
  );
}

class _CarryScope extends InheritedWidget {
  const _CarryScope({
    required this.keys,
    required this.animation,
    required this.written,
    required this.onCard,
    required super.child,
  });

  final CarryKeys keys;
  final Animation<double> animation, written;

  /// The screen's card has been laid out: the travelling one can set off.
  final VoidCallback onCard;

  @override
  bool updateShouldNotify(_CarryScope old) =>
      keys != old.keys || animation != old.animation;
}

/// Marks where a travelling part lands on the screen a card opened. The
/// card itself stays hidden until the travelling one arrives. Does nothing
/// on a screen opened any other way.
class CarryTarget extends StatelessWidget {
  const CarryTarget(
    this.part, {
    super.key,
    required this.child,
    this.fromNumber = false,
  });

  final CarryPart part;
  final Widget child;

  /// For a card whose number lands away from its top left (on a chart's
  /// bar): the card is uncovered outward from the number instead.
  final bool fromNumber;

  @override
  Widget build(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_CarryScope>();
    if (scope == null) return child;
    if (part == CarryPart.card) {
      WidgetsBinding.instance.addPostFrameCallback((_) => scope.onCard());
    }
    return switch (part) {
      CarryPart.icon => KeyedSubtree(key: scope.keys.icon, child: child),
      CarryPart.number => KeyedSubtree(key: scope.keys.number, child: child),
      CarryPart.card => FadeTransition(
        opacity: scope.animation.drive(CurveTween(curve: carryLanding)),
        child: AnimatedBuilder(
          animation: scope.written,
          child: KeyedSubtree(key: scope.keys.card, child: child),
          // Uncovered from the top left corner to the bottom right, the
          // way the lines would be written, or outward from the number.
          builder: (context, card) {
            final written = Curves.easeOutCubic.transform(scope.written.value);
            if (written >= 1) return card!;
            return ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) {
                final at = written * 1.35;
                final number = _rectOf(scope.keys.number);
                final whole = _rectOf(scope.keys.card);
                if (!fromNumber || number == null || whole == null) {
                  return LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: const [Colors.white, Colors.transparent],
                    stops: [(at - .35).clamp(0, 1), at.clamp(0, 1)],
                  ).createShader(bounds);
                }
                // In shortest sides of the card: enough to reach any corner.
                final radius = .02 + written * 1.7;
                return RadialGradient(
                  center: Alignment(
                    (number.center.dx - whole.left) / whole.width * 2 - 1,
                    (number.center.dy - whole.top) / whole.height * 2 - 1,
                  ),
                  radius: radius,
                  colors: const [Colors.white, Colors.transparent],
                  stops: [((radius - .35) / radius).clamp(0, 1), 1],
                ).createShader(bounds);
              },
              child: card,
            );
          },
        ),
      ),
    };
  }
}

/// The card, its icon and its number on their way between the tapped card
/// and the screen's own.
class _CarryFlight extends StatelessWidget {
  const _CarryFlight({
    required this.animation,
    required this.origin,
    required this.card,
    required this.icon,
    required this.number,
    required this.to,
    required this.numberFont,
    required this.unitStyle,
    this.iconChild,
    this.iconAt,
    this.iconInner,
    this.numberText,
    this.numberStyle,
  });

  final Animation<double> animation;
  final Offset origin;
  final Rect card;
  final Rect? icon, number;
  final Rect? Function(CarryPart part) to;
  final double? Function() numberFont;
  final TextStyle? Function() unitStyle;
  final Widget? iconChild, iconInner;
  final Widget Function(double t)? iconAt;
  final String? numberText;
  final TextStyle? numberStyle;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    builder: (context, _) {
      final value = animation.value;
      if (value == 1) return const SizedBox.shrink();
      final colors = context.vivordoColors;
      final t = Curves.fastOutSlowIn.transform(value);
      // Until the screen has laid its card out, the copy waits in place.
      final cardNow = Rect.lerp(
        card,
        to(CarryPart.card)?.shift(origin) ?? card,
        t,
      )!;

      /// A part on its way to [key]; one the screen doesn't have rides
      /// along with the card and has faded out by halfway.
      Widget part(Rect from, CarryPart key, Widget child) {
        final target = to(key)?.shift(origin);
        return Positioned.fromRect(
          rect: target == null
              ? from.shift(cardNow.topLeft - card.topLeft)
              : Rect.lerp(from, target, t)!,
          child: Opacity(
            opacity: target == null ? (1 - value * 2).clamp(0.0, 1.0) : 1,
            child: child,
          ),
        );
      }

      /// The number, growing from the size the card writes it in to the
      /// size the screen does. Its left edge and middle line travel, so a
      /// screen that words it differently ("481 kcal", then "481") still
      /// gets one steady change of size, never a squeeze to fit.
      Widget numberCopy(Rect from, String text, Color ink) {
        final target = to(CarryPart.number)?.shift(origin);
        final size = numberStyle?.fontSize, font = numberFont();
        final grown = target == null
            ? 1.0
            : size != null && font != null
            ? font / size
            : target.height / from.height;
        // "481 kcal": the number, then its unit.
        final unit = target == null
            ? null
            : RegExp(r'^([\d,.]+)( \D+)$').firstMatch(text);
        final small = unitStyle();
        final style = (numberStyle ?? const TextStyle()).copyWith(
          // Ends in the colour the screen writes it in.
          color: Color.lerp(numberStyle?.color ?? ink, ink, t),
        );
        return Positioned.fromRect(
          rect: target == null
              ? from.shift(cardNow.topLeft - card.topLeft)
              : from.shift(
                  Offset(
                    lerpDouble(from.left, target.left, t)! - from.left,
                    lerpDouble(from.center.dy, target.center.dy, t)! -
                        from.center.dy,
                  ),
                ),
          child: Opacity(
            opacity: target == null ? (1 - value * 2).clamp(0.0, 1.0) : 1,
            child: Transform.scale(
              scale: lerpDouble(1, grown, t),
              alignment: Alignment.centerLeft,
              child: Text.rich(
                TextSpan(
                  text: unit?.group(1) ?? text,
                  children: [
                    // The screen writes the unit small beside the number,
                    // so it shrinks to that on the way: evenly, whatever
                    // the number around it is growing by.
                    if (unit != null && small?.fontSize != null)
                      TextSpan(
                        text: unit.group(2),
                        style: TextStyle(
                          fontSize:
                              lerpDouble(style.fontSize, small!.fontSize, t)! /
                              lerpDouble(1, grown, t)!,
                          fontWeight: FontWeight.lerp(
                            style.fontWeight,
                            small.fontWeight ?? FontWeight.normal,
                            t,
                          ),
                          color: Color.lerp(
                            numberStyle?.color ?? ink,
                            small.color ?? ink,
                            t,
                          ),
                        ),
                      )
                    else if (unit != null)
                      TextSpan(text: unit.group(2)),
                  ],
                ),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
                style: style,
              ),
            ),
          ),
        );
      }

      return IgnorePointer(
        child: Opacity(
          opacity: 1 - carryLanding.transform(value),
          child: Material(
            type: MaterialType.transparency,
            child: Stack(
              children: [
                Positioned.fromRect(
                  rect: cardNow,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.card,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: colors.border),
                    ),
                  ),
                ),
                if ((icon, iconAt) case (final from?, final at?))
                  part(
                    from,
                    CarryPart.icon,
                    Stack(
                      alignment: Alignment.center,
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fill(child: at(t)),
                        if (iconInner case final inner?)
                          Opacity(
                            opacity: (1 - value * 2).clamp(0.0, 1.0),
                            child: inner,
                          ),
                      ],
                    ),
                  )
                else if ((icon, iconChild) case (final from?, final child?))
                  part(
                    from,
                    CarryPart.icon,
                    FittedBox(
                      child: SizedBox.fromSize(
                        size: from.size,
                        child: Stack(
                          alignment: Alignment.center,
                          clipBehavior: Clip.none,
                          children: [
                            child,
                            if (iconInner case final inner?)
                              Opacity(
                                opacity: (1 - value * 2).clamp(0.0, 1.0),
                                child: inner,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if ((number, numberText) case (final from?, final text?))
                  numberCopy(from, text, colors.textPrimary),
              ],
            ),
          ),
        ),
      );
    },
  );
}
