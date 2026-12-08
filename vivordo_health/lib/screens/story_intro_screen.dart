import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/daily_brief_card.dart' show CapacityRingPainter;
import '../widgets/home_capacity_card.dart' show capacityGradient;

/// Onboarding as one moving scene: health data pours into a Capacity ring,
/// Apple Health makes it the person's own, the day's events fly out of it,
/// and moving one event fixes the day.
///
/// ponytail: a prototype. "Allow" on the two sheets stands in for the real
/// Apple Health and calendar permissions, and the numbers and events are
/// samples; wire [HealthService] and the calendar in when it replaces
/// onboarding.
class StoryIntroScreen extends StatefulWidget {
  const StoryIntroScreen({
    super.key,
    required this.onDone,
    this.connectHealth,
    this.todayCapacity,
    this.connectCalendar,
    this.endsAtPaywall = false,
  });

  /// The button at the very end.
  final VoidCallback onDone;

  /// The real Health permission, and whether it was given. Null (previews
  /// and tests) shows a stand-in sheet and sample readings.
  final Future<bool> Function()? connectHealth;

  /// Today's real Capacity once Health is connected, or null when it isn't
  /// worked out in time; the sample stays, labelled as one.
  final Future<int?> Function()? todayCapacity;

  /// Links a real calendar, and whether it worked. The day that follows is
  /// a sample either way.
  final Future<bool> Function()? connectCalendar;

  /// The paywall follows [onDone], with the real price: "Start my free
  /// month" goes straight on.
  final bool endsAtPaywall;

  @override
  State<StoryIntroScreen> createState() => _StoryIntroScreenState();
}

enum _Stage { hook, sample, mine, day, end }

enum _Ask { health, calendar }

// (icon, label, what it adds to the sample Capacity, the person's reading)
const _signals = [
  (CupertinoIcons.moon_fill, 'Sleep', 37, '7h 40m'),
  (CupertinoIcons.waveform_path_ecg, 'HRV', 29, '62 ms'),
  (CupertinoIcons.heart_fill, 'Resting heart rate', 16, '54 bpm'),
];
const _events = [
  ('9:00', 'Team standup', 6),
  ('2:00', 'Client pitch', 26),
  ('4:00', 'Write quarterly report', 24),
];
const _movable = 2; // the one a person could really move
const _mine = 86; // Capacity once Apple Health is read

const _recap = [
  (CupertinoIcons.moon_fill, 'Your body fills it'),
  (CupertinoIcons.calendar, 'Your day spends it'),
  (CupertinoIcons.shield_fill, 'Vivordo warns you before you burn out'),
];

const _pale = Color(0xFFE4DEFF);
const _glass = Color(0x29FFFFFF);
const _ink = Color(0xFF4B3FB5);
const _rowHeight = 56.0;
const _energyHeight = 78.0;

class _StoryIntroScreenState extends State<StoryIntroScreen>
    with TickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 750),
    value: 1,
  );
  late final _shine = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1700),
  );
  late final _drift = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  );
  final _timers = <Timer>[];

  var _stage = _Stage.hook;
  int _base = 0;
  final _flying = <int>{}, _poured = <int>{};
  int _landed = 0; // events that have arrived on today
  bool _moved = false, _saved = false, _reading = false, _skipped = false;
  _Ask? _ask;

  /// Today's real Capacity, when [StoryIntroScreen.todayCapacity] gave one.
  int? _real;
  bool _linked = false;

  bool get _live => widget.connectHealth != null;

  String get _tag => switch (_stage) {
    _Stage.hook || _Stage.sample => 'Sample',
    _Stage.mine => _live && _real == null ? 'Sample' : 'Your data',
    _ => _skipped || _live ? 'Sample day' : 'Your data',
  };
  bool _still = false;

  bool get _allIn => _landed == _events.length;

  int get _capacity {
    var value = _base;
    for (var i = 0; i < _landed; i++) {
      if (!(_moved && i == _movable)) value -= _events[i].$3;
    }
    return value;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _shine.stop();
      _drift.stop();
    } else {
      if (!_shine.isAnimating) _shine.repeat();
      if (!_drift.isAnimating) _drift.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _pulse.dispose();
    _shine.dispose();
    _drift.dispose();
    super.dispose();
  }

  Duration _ms(int ms) => _still ? Duration.zero : Duration(milliseconds: ms);

  /// Runs [then] after [ms], or right away with Reduce Motion.
  void _after(int ms, VoidCallback then) {
    if (_still) return then();
    _timers.add(
      Timer(Duration(milliseconds: ms), () {
        if (mounted) then();
      }),
    );
  }

  void _ripple() {
    if (!_still) _pulse.forward(from: 0);
  }

  void _tapSignal(int i) {
    if (_flying.contains(i)) return;
    HapticFeedback.selectionClick();
    setState(() => _flying.add(i));
    if (_still) _pour(i);
  }

  void _pour(int i) {
    if (!_poured.add(i)) return;
    HapticFeedback.lightImpact();
    _ripple();
    setState(() => _base += _signals[i].$3);
    if (_poured.length == _signals.length) {
      _after(900, () {
        HapticFeedback.mediumImpact();
        _ripple();
        setState(() => _stage = _Stage.sample);
      });
    }
  }

  void _connectHealth() {
    setState(() {
      _ask = null;
      _reading = true;
      _base = 0;
    });
    _after(900, () {
      HapticFeedback.mediumImpact();
      _ripple();
      setState(() {
        _reading = false;
        _base = _mine;
        _stage = _Stage.mine;
      });
    });
  }

  /// The real permission, then today's real Capacity if it's ready in time.
  Future<void> _connectRealHealth() async {
    setState(() {
      _reading = true;
      _base = 0;
    });
    final granted = await widget.connectHealth!();
    final score = granted ? await widget.todayCapacity?.call() : null;
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    _ripple();
    setState(() {
      _reading = false;
      _real = score;
      _base = score ?? _mine;
      _stage = _Stage.mine;
    });
  }

  Future<void> _linkCalendar() async {
    final linked = await widget.connectCalendar!();
    if (!mounted) return;
    _linked = linked;
    _showDay(skipped: !linked);
  }

  void _showDay({required bool skipped}) {
    setState(() {
      _ask = null;
      _skipped = skipped;
      // The sample day is priced against the sample Capacity.
      _base = _mine;
      _stage = _Stage.day;
    });
    for (var i = 0; i < _events.length; i++) {
      // After the energy line has drawn.
      _after(3400 + i * 800, () {
        setState(() => _landed = i + 1);
        _ripple();
        // The day tipping into Low lands harder.
        _capacity < 50
            ? HapticFeedback.heavyImpact()
            : HapticFeedback.lightImpact();
      });
    }
  }

  void _moveToTomorrow() {
    if (!_allIn || _moved) return;
    HapticFeedback.mediumImpact();
    _ripple();
    setState(() => _moved = true);
  }

  (String, String) get _copy => switch (_stage) {
    _ when _reading && _live => (
      'Reading last night.',
      'This takes a moment the first time.',
    ),
    _Stage.hook => (
      'You already use your health data for fitness. Why not everything else?',
      'Tap each one to add it in.',
    ),
    _Stage.sample => (
      'It adds up to your Capacity.',
      'What you have for the whole day, not just the gym. This one’s a '
          'sample.',
    ),
    _Stage.mine when _live && _real == null => (
      'Here’s a sample for now.',
      'Yours shows on Home once your Health data is in.',
    ),
    _Stage.mine => (
      '$_base. That’s yours today.',
      _live
          ? 'From last night’s sleep and recovery.'
          : 'From last night’s sleep and recovery. Your usual is 81.',
    ),
    _Stage.day when _moved => (
      'Plan the day you actually have.',
      'One move, and there’s enough left for the pitch.',
    ),
    _Stage.day when _allIn => (
      'Today takes more than you have.',
      'The pitch can’t move. Drag the report to tomorrow.',
    ),
    _Stage.day when _landed == 0 => (
      'Your sleep shapes the day.',
      _live
          ? 'It sets your energy: a morning peak, an afternoon dip, a second '
                'wind.'
          : 'After ${_signals[0].$4} you’re sharpest around 10, with a dip '
                'after 2.',
    ),
    _Stage.day => (
      'Your day spends it.',
      _linked
          ? 'Calendar linked. Here’s a sample day: every meeting takes some.'
          : _skipped
          ? 'Here’s a sample day. Every meeting and errand takes some.'
          : 'Every meeting, errand and dinner takes some.',
    ),
    _Stage.end when _saved => (
      'You’re in. See you in the morning.',
      'Your first morning brief arrives with tomorrow’s Capacity.',
    ),
    _Stage.end => (
      'Your health data, for everything else.',
      _skipped
          ? 'Your Capacity is ready every morning. Link your calendar any '
                'time to see your own day against it.'
          : 'Every morning Vivordo has your Capacity ready, with your day '
                'laid against it.',
    ),
  };

  /// Fades and slides [child] in once, after [delay]; from [from] away and
  /// [scale] its size.
  Widget _appear({
    Key? key,
    int delay = 0,
    int ms = 480,
    Offset from = const Offset(0, 34),
    double scale = 1,
    required Widget child,
  }) => TweenAnimationBuilder<double>(
    key: key,
    tween: Tween(begin: 0, end: 1),
    duration: _ms(delay + ms),
    curve: Interval(delay / (delay + ms), 1, curve: Curves.easeOutCubic),
    builder: (context, t, child) => Opacity(
      opacity: t.clamp(0, 1),
      child: Transform.translate(
        offset: from * (1 - t),
        child: Transform.scale(scale: scale + (1 - scale) * t, child: child),
      ),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final light = Theme.of(context).brightness == Brightness.light;
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final top = pad.top;
    final capacity = _capacity;
    final calm = _reading || _stage == _Stage.hook || _stage == _Stage.sample;
    // The scene dims as the day takes more than there is.
    final dusk = calm || capacity >= 80
        ? 0.0
        : capacity >= 50
        ? .15
        : .45;

    // Where the ring sits and how big it is, and where the stage begins.
    final (ringSize, ringTop, stageTop) = switch (_stage) {
      _Stage.hook => (170.0, top + 215, top + 415),
      _Stage.sample => (250.0, top + 230, top + 500),
      _Stage.mine => (196.0, top + 215, top + 440),
      _Stage.day => (96.0, top + 52, top + 184),
      _Stage.end => (204.0, top + 205, top + 440),
    };
    final ringLeft = _stage == _Stage.day
        ? size.width - 24 - ringSize
        : (size.width - ringSize) / 2;
    final ringCentre = Offset(ringLeft + ringSize / 2, ringTop + ringSize / 2);
    final (title, body) = _copy;

    return Scaffold(
      body: AnimatedContainer(
        duration: _ms(900),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              for (final c in capacityGradient(light))
                Color.lerp(c, const Color(0xFF140F3C), dusk)!,
            ],
            stops: const [0, 0.58, 1],
          ),
        ),
        child: Stack(
          children: [
            if (!_still) ..._orbs(size),
            // Whose numbers these are.
            Positioned(
              top: top + 8,
              right: 24,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _glass,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _tag,
                  style: const TextStyle(color: _pale, fontSize: 13),
                ),
              ),
            ),
            Positioned(
              top: top + 52,
              left: 24,
              child: AnimatedContainer(
                duration: _ms(600),
                curve: Curves.easeInOutCubic,
                width: _stage == _Stage.day
                    ? size.width - 48 - 96 - 16
                    : size.width - 48,
                child: AnimatedSwitcher(
                  duration: _ms(420),
                  reverseDuration: _ms(180),
                  switchInCurve: Curves.easeOutCubic,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.topLeft,
                    children: [...previous, ?current],
                  ),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween(
                        begin: const Offset(0, .12),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: Column(
                    key: ValueKey(title + body),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        body,
                        style: const TextStyle(
                          color: _pale,
                          fontSize: 16,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // What's under the ring, swapped whole between steps.
            Positioned.fill(
              child: AnimatedSwitcher(
                duration: _ms(250),
                switchOutCurve: Curves.easeIn,
                layoutBuilder: (current, previous) =>
                    Stack(children: [...previous, ?current]),
                child: Padding(
                  key: ValueKey((_stage, _saved)),
                  padding: EdgeInsets.fromLTRB(24, stageTop, 24, 0),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: _stageContent(size, stageTop, ringCentre),
                  ),
                ),
              ),
            ),
            AnimatedPositioned(
              duration: _ms(850),
              curve: Curves.easeInOutCubic,
              left: ringLeft,
              top: ringTop,
              width: ringSize,
              height: ringSize,
              child: _appear(
                delay: 200,
                ms: 700,
                from: const Offset(0, 60),
                scale: .3,
                child: _ring(capacity),
              ),
            ),
            Positioned(
              left: 24,
              right: 24,
              bottom: pad.bottom + 16,
              child: AnimatedSwitcher(
                duration: _ms(300),
                child: KeyedSubtree(
                  key: ValueKey((_stage, _saved, _moved, _reading)),
                  child: _actions(),
                ),
              ),
            ),
            if (_ask != null) _sheet(_ask!, pad.bottom),
          ],
        ),
      ),
    );
  }

  /// Two soft circles drifting behind everything, so the scene is never
  /// quite still.
  List<Widget> _orbs(Size size) => [
    for (final (left, top, diameter, sign) in [
      (-90.0, size.height * .55, 260.0, 1.0),
      (size.width - 120, size.height * .12, 190.0, -1.0),
    ])
      AnimatedBuilder(
        animation: _drift,
        builder: (context, child) => Positioned(
          left: left + 40 * sign * _drift.value,
          top: top - 60 * _drift.value,
          child: child!,
        ),
        child: Container(
          width: diameter,
          height: diameter,
          decoration: const BoxDecoration(
            color: Color(0x12FFFFFF),
            shape: BoxShape.circle,
          ),
        ),
      ),
  ];

  Widget _ring(int capacity) {
    final level = _reading
        ? 'Reading'
        : _stage == _Stage.hook
        ? 'Capacity'
        : capacity >= 80
        ? 'High'
        : capacity >= 50
        ? 'Moderate'
        : 'Low';
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, _) => Opacity(
              opacity: (1 - _pulse.value) * .7,
              child: Transform.scale(
                scale: 1 + .6 * _pulse.value,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.fromBorderSide(
                      BorderSide(color: Colors.white, width: 2),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: capacity.toDouble()),
            duration: _ms(700),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) => LayoutBuilder(
              builder: (context, box) => CustomPaint(
                painter: CapacityRingPainter(
                  morning: 100,
                  left: value,
                  booked: 0,
                  stroke: box.maxWidth * .085,
                ),
                child: Center(
                  child: FittedBox(
                    child: Padding(
                      padding: const EdgeInsets.all(34),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _stage == _Stage.hook && _poured.isEmpty
                                ? '–'
                                : '${value.round()}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 56,
                              height: 1,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -1.5,
                            ),
                          ),
                          Text(
                            level,
                            style: TextStyle(
                              color: _pale,
                              // Still readable when the ring is small.
                              fontSize: _stage == _Stage.day ? 24 : 15,
                              fontWeight: FontWeight.w600,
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
      ],
    );
  }

  Widget _stageContent(Size size, double stageTop, Offset ringCentre) {
    final middle = size.width / 2;
    switch (_stage) {
      case _Stage.hook:
        return Column(
          children: [
            for (var i = 0; i < _signals.length; i++)
              _appear(
                delay: 900 + i * 500,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: _flying.contains(i) ? 1 : 0),
                  duration: _ms(560),
                  curve: Curves.easeInCubic,
                  onEnd: () {
                    if (_flying.contains(i)) _pour(i);
                  },
                  // Off to the ring's centre, shrinking as it goes.
                  builder: (context, t, child) => Opacity(
                    opacity: _poured.contains(i) ? 0 : 1 - .7 * t,
                    child: Transform.translate(
                      offset:
                          (ringCentre -
                              Offset(
                                middle,
                                stageTop + i * _rowHeight + _rowHeight / 2,
                              )) *
                          t,
                      child: Transform.scale(scale: 1 - .88 * t, child: child),
                    ),
                  ),
                  child: GestureDetector(
                    onTap: () => _tapSignal(i),
                    child: _row(
                      leading: Icon(
                        _signals[i].$1,
                        size: 18,
                        color: Colors.white,
                      ),
                      title: _signals[i].$2,
                      trailing: const Icon(
                        CupertinoIcons.add,
                        size: 16,
                        color: Colors.white,
                      ),
                      shine: !_flying.contains(i),
                    ),
                  ),
                ),
              ),
          ],
        );
      case _Stage.sample:
        return const SizedBox.shrink();
      case _Stage.mine:
        return Column(
          children: [
            for (var i = 0; i < _signals.length; i++)
              _appear(
                delay: 200 + i * 140,
                ms: 520,
                from: const Offset(120, 0),
                child: _row(
                  leading: Icon(_signals[i].$1, size: 18, color: Colors.white),
                  title: _signals[i].$2,
                  // Sample readings are never shown as the person's own.
                  trailing: _real != null
                      ? const Icon(
                          CupertinoIcons.check_mark,
                          size: 16,
                          color: Colors.white,
                        )
                      : _value(_signals[i].$4),
                ),
              ),
          ],
        );
      case _Stage.day:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _appear(delay: 500, ms: 500, child: _energyLine()),
            _appear(
              delay: 150,
              ms: 700,
              from: const Offset(0, 220),
              child: _lane(
                'Today',
                _skipped ? 'A sample day' : 'Reading your calendar',
                [
                  for (var i = 0; i < _landed; i++)
                    if (!(_moved && i == _movable))
                      // Out of the ring and into the day.
                      _appear(
                        key: ValueKey('event $i'),
                        ms: 650,
                        from:
                            ringCentre -
                            Offset(
                              middle,
                              stageTop + _energyHeight + 60 + i * _rowHeight,
                            ),
                        scale: .15,
                        child: _eventTile(i),
                      ),
                ],
              ),
            ),
            if (_allIn) ...[
              _appear(
                key: ValueKey('burnout $_moved'),
                delay: _moved ? 250 : 700,
                ms: 520,
                from: Offset.zero,
                scale: .9,
                child: _burnout(),
              ),
              _appear(
                delay: 1500,
                ms: 600,
                from: const Offset(140, 0),
                child: DragTarget<int>(
                  onWillAcceptWithDetails: (_) => !_moved,
                  onAcceptWithDetails: (_) => _moveToTomorrow(),
                  builder: (context, over, _) =>
                      _lane('Tomorrow', 'Drop the report here', [
                        if (_moved)
                          _appear(
                            ms: 420,
                            from: Offset.zero,
                            scale: 1.12,
                            child: _eventTile(_movable),
                          ),
                      ], lit: over.isNotEmpty),
                ),
              ),
            ],
          ],
        );
      case _Stage.end:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: _saved
              ? [
                  _appear(
                    delay: 200,
                    child: _recapRow(
                      CupertinoIcons.check_mark,
                      'You’re all set',
                    ),
                  ),
                ]
              : [
                  for (final (i, line) in _recap.indexed)
                    _appear(
                      delay: 700 + i * 450,
                      child: _recapRow(line.$1, line.$2),
                    ),
                ],
        );
    }
  }

  Widget _actions() {
    final Widget content;
    if (_reading) {
      content = const SizedBox.shrink();
    } else if (_stage == _Stage.sample) {
      content = _button(
        'Connect Apple Health',
        _live ? _connectRealHealth : () => setState(() => _ask = _Ask.health),
      );
    } else if (_stage == _Stage.mine) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _button(
            'Add my calendar',
            widget.connectCalendar != null
                ? _linkCalendar
                : () => setState(() => _ask = _Ask.calendar),
          ),
          TextButton(
            onPressed: () => _showDay(skipped: true),
            child: const Text(
              'Skip for now',
              style: TextStyle(color: _pale, fontSize: 15),
            ),
          ),
        ],
      );
    } else if (_stage == _Stage.day && _moved) {
      content = _button('Continue', () {
        _after(400, _ripple);
        setState(() => _stage = _Stage.end);
      });
    } else if (_stage == _Stage.end && !_saved) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _button('Start my free month', () {
            HapticFeedback.mediumImpact();
            _ripple();
            setState(() => _saved = true);
            if (widget.endsAtPaywall) widget.onDone();
          }),
          if (!widget.endsAtPaywall) ...[
            const SizedBox(height: 8),
            const Text(
              'Then CA\$69.99 a year. Cancel any time.',
              style: TextStyle(color: _pale, fontSize: 13),
            ),
          ],
        ],
      );
    } else if (_stage == _Stage.end) {
      content = _button('Open my day', widget.onDone);
    } else {
      return const SizedBox.shrink();
    }
    return _appear(delay: 350, ms: 450, child: content);
  }

  /// Stands in for the system permission sheet.
  Widget _sheet(_Ask ask, double bottom) {
    final (icon, title, body, allow) = switch (ask) {
      _Ask.health => (
        CupertinoIcons.heart_fill,
        'Read your Health data',
        'Sleep, heart rate and HRV. Vivordo never writes to Apple Health.',
        _connectHealth,
      ),
      _Ask.calendar => (
        CupertinoIcons.calendar,
        'See your calendar',
        'So today’s events can be laid against your Capacity.',
        () => _showDay(skipped: false),
      ),
    };
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0x73140F3C),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: _appear(
            ms: 320,
            from: const Offset(0, 300),
            child: Container(
              margin: EdgeInsets.fromLTRB(12, 0, 12, bottom + 12),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(28),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: _ink, size: 26),
                  const SizedBox(height: 8),
                  Text(
                    title,
                    style: const TextStyle(
                      color: Color(0xFF1C1C1E),
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    body,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFF66667A),
                      fontSize: 15,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 14),
                  _button('Allow', allow, fill: _ink, text: Colors.white),
                  const SizedBox(height: 8),
                  _button(
                    'Not now',
                    () => setState(() => _ask = null),
                    fill: const Color(0xFFEEEDFE),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The app's burnout check, as it would read on a day like this.
  Widget _burnout() {
    final (dot, tint, label) = _moved
        ? (
            const Color(0xFF5DCAA5),
            const Color(0xFF9FE1CB),
            'Burnout check · steady',
          )
        : (
            const Color(0xFFEF9F27),
            const Color(0xFFFAC775),
            'Burnout check · worth watching',
          );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: const Color(0x610F0A32),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    color: tint,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (!_moved) ...[
            const SizedBox(height: 5),
            const Text(
              'Days that take more than you have are how a slide starts.',
              style: TextStyle(color: Colors.white, fontSize: 14, height: 1.35),
            ),
          ],
        ],
      ),
    );
  }

  /// Home's Your day energy line: the day's energy as last night's sleep
  /// set it, drawn along the day before the events land on it.
  Widget _energyLine() => SizedBox(
    height: _energyHeight,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Your energy today, from last night’s sleep',
          style: TextStyle(
            color: _pale,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: _ms(2600),
            curve: const Interval(.4, 1, curve: Curves.easeInOutCubic),
            builder: (context, t, _) =>
                CustomPaint(painter: _EnergyLinePainter(t)),
          ),
        ),
        const SizedBox(height: 10),
      ],
    ),
  );

  Widget _lane(
    String name,
    String hint,
    List<Widget> tiles, {
    bool lit = false,
  }) => AnimatedContainer(
    duration: const Duration(milliseconds: 160),
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
    decoration: BoxDecoration(
      color: lit ? const Color(0x47FFFFFF) : const Color(0x24FFFFFF),
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: lit ? Colors.white : const Color(0x38FFFFFF)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          name,
          style: const TextStyle(
            color: _pale,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        if (tiles.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 14),
            child: Text(
              hint,
              textAlign: TextAlign.center,
              style: const TextStyle(color: _pale, fontSize: 14),
            ),
          ),
        ...tiles,
      ],
    ),
  );

  Widget _eventTile(int i) {
    final event = _events[i];
    final movable = i == _movable && _allIn && !_moved;
    final tile = _row(
      leading: SizedBox(
        width: 40,
        child: Text(
          event.$1,
          style: const TextStyle(color: _pale, fontSize: 13),
        ),
      ),
      title: event.$2,
      trailing: _value('−${event.$3}'),
      shine: movable,
    );
    if (!movable) return tile;
    return LayoutBuilder(
      builder: (context, box) => Draggable<int>(
        data: i,
        feedback: Material(
          color: Colors.transparent,
          child: SizedBox(width: box.maxWidth, child: tile),
        ),
        childWhenDragging: Opacity(opacity: .3, child: tile),
        onDragStarted: HapticFeedback.selectionClick,
        child: GestureDetector(onTap: _moveToTomorrow, child: tile),
      ),
    );
  }

  Widget _value(String text) => Text(
    text,
    style: const TextStyle(
      color: Colors.white,
      fontSize: 15,
      fontWeight: FontWeight.w700,
    ),
  );

  /// A glass row; with [shine], a light sweeps across it to say "touch me".
  Widget _row({
    required Widget leading,
    required String title,
    required Widget trailing,
    bool shine = false,
  }) => Container(
    margin: const EdgeInsets.only(bottom: 8),
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: shine ? const Color(0x3DFFFFFF) : _glass,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Stack(
      children: [
        if (shine && !_still)
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _shine,
              builder: (context, child) => Align(
                alignment: Alignment(-1.6 + 3.2 * _shine.value, 0),
                child: child,
              ),
              child: Container(
                width: 70,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Color(0x00FFFFFF),
                      Color(0x8CFFFFFF),
                      Color(0x00FFFFFF),
                    ],
                  ),
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              trailing,
            ],
          ),
        ),
      ],
    ),
  );

  Widget _recapRow(IconData icon, String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: const BoxDecoration(
            color: Color(0x2EFFFFFF),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 19, color: Colors.white),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _button(
    String label,
    VoidCallback onPressed, {
    Color fill = Colors.white,
    Color text = _ink,
  }) => SizedBox(
    width: double.infinity,
    height: 54,
    child: FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: fill,
        foregroundColor: text,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
    ),
  );
}

/// A sample day's energy, wake to bedtime: groggy, the morning peak, the
/// afternoon dip, a second wind, then winding down.
// ponytail: fixed sample shape; use forecastEnergy once real sleep is read.
class _EnergyLinePainter extends CustomPainter {
  _EnergyLinePainter(this.draw);

  final double draw;

  static const _points = [
    Offset(0, .35),
    Offset(.19, .95),
    Offset(.47, .45),
    Offset(.69, .72),
    Offset(1, .12),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    Offset at(Offset p) => Offset(p.dx * size.width, (1 - p.dy) * size.height);
    final line = Path()..moveTo(at(_points.first).dx, at(_points.first).dy);
    for (var i = 1; i < _points.length; i++) {
      final a = at(_points[i - 1]), b = at(_points[i]);
      final mid = (a.dx + b.dx) / 2;
      line.cubicTo(mid, a.dy, mid, b.dy, b.dx, b.dy);
    }
    final metric = line.computeMetrics().first;
    final drawn = metric.extractPath(0, metric.length * draw);
    final end = metric.getTangentForOffset(metric.length * draw)!.position;
    canvas.drawPath(
      Path.from(drawn)
        ..lineTo(end.dx, size.height)
        ..lineTo(0, size.height)
        ..close(),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x40FFFFFF), Color(0x00FFFFFF)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      drawn,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round,
    );
    if (draw > 0 && draw < 1) {
      canvas.drawCircle(end, 4, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_EnergyLinePainter old) => old.draw != draw;
}
