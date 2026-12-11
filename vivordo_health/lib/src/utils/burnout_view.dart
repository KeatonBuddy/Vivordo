import 'units.dart';

/// Days of history the first (early) burnout check needs: 14 of normal and
/// the last 7 (functions/burnout.js). The full check follows at about 6
/// weeks.
const burnoutLearningDays = 21;

/// One area (Capacity, Effort or Mood) in the last 2 weeks vs its normal.
class BurnoutArea {
  const BurnoutArea(this.name, this.word, this.state, [this.worse = '']);

  final String name;

  /// "lower" or "heavier".
  final String worse;

  /// "Lower · 11 of 14 days", "Slightly heavier", "About usual"…
  final String word;

  /// "worse", "slightly" or "usual"; "none" without enough data yet.
  final String state;
}

/// What My Day shows for the nightly burnout check
/// (`scores_daily/{day}.burnout`, functions/burnout.js).
class BurnoutView {
  const BurnoutView({
    required this.level,
    required this.title,
    required this.body,
    required this.areas,
    required this.drivers,
    required this.suggestions,
    this.learningProgress,
    this.early = false,
  });

  /// "learning", "steady", "watch" or "warning".
  final String level;
  final String title, body;
  final List<BurnoutArea> areas;

  /// What's behind it, e.g. "Sleep 6h 10m a night" with usual "7h 05m";
  /// [rising] when the number went up (resting heart rate), not down.
  final List<({String now, String? usual, bool rising})> drivers;
  final List<String> suggestions;

  /// 0–1 towards the first check while learning.
  final double? learningProgress;

  /// An early check: the last week against the first few, which can watch
  /// but never warn.
  final bool early;

  /// The check in words, for Vivordo AI when the user talks it through.
  String get chatContext => [
    'Level: $level${early ? ' (an early check, from the first few weeks)' : ''}.',
    for (final a in areas) '${a.name}: ${a.word}.',
    if (drivers.isNotEmpty)
      'Behind it: ${drivers.map((d) => d.usual == null ? d.now : '${d.now} (usual ${d.usual})').join('; ')}.',
    if (suggestions.isNotEmpty) 'The app suggested: ${suggestions.join('; ')}.',
  ].join('\n');

  static BurnoutView? fromMap(Map<String, dynamic>? data, String evaluatedDay) {
    final level = data?['level'];
    if (data == null || level is! String) return null;
    final areas = (data['areas'] as Map?) ?? const {};
    final early = data['early'] == true;
    BurnoutArea area(String name, String worse, String label) {
      final a = areas[name];
      if (a is! Map) return BurnoutArea(label, 'Not enough data yet', 'none');
      if (a['elevated'] == true) {
        return BurnoutArea(
          label,
          '$worse · ${a['worseDays']} of ${a['days']} days',
          'worse',
          '${worse.toLowerCase()} than usual on ${a['worseDays']} of the last '
              '${a['days']} days',
        );
      }
      if ((a['score'] as num? ?? 0) > 0) {
        return BurnoutArea(
          label,
          'Slightly ${worse.toLowerCase()}',
          'slightly',
        );
      }
      return BurnoutArea(label, 'About usual', 'usual');
    }

    final list = [
      area('capacity', 'Lower', 'Capacity'),
      area('effort', 'Heavier', 'Effort'),
      area('mood', 'Lower', 'Mood'),
    ];
    final strained = {
      for (final a in list)
        if (a.state == 'worse') a.name,
    };
    final drivers = [
      for (final d in (data['drivers'] as List? ?? const []).whereType<Map>())
        ?_driverText(d),
    ];
    final driverNames = {
      for (final d in (data['drivers'] as List? ?? const []).whereType<Map>())
        d['name'],
    };

    String title;
    String body;
    double? progress;
    switch (level) {
      case 'learning':
        final days = (data['learningDays'] as num? ?? 0).toInt();
        progress = (days / burnoutLearningDays).clamp(0, 1).toDouble();
        title = 'Learning your normal';
        body =
            'Vivordo needs about 3 weeks of Capacity, Effort and Mood '
            'for a first check. ${days.clamp(0, burnoutLearningDays)} of '
            '$burnoutLearningDays days so far.';
      case 'watch':
        title = switch (strained.firstOrNull) {
          'Effort' => 'Your days have been heavier than usual',
          'Mood' => 'Your mood has been lower than usual',
          _ => 'Your energy has been lower than usual',
        };
        final first = list.firstWhere(
          (a) => a.state == 'worse',
          orElse: () => list.first,
        );
        final steady = list
            .where((a) => a.state == 'usual')
            .map((a) => a.name)
            .toList();
        body =
            '${first.name} has been ${first.worse}'
            '${steady.isEmpty ? '' : ', while ${_join(steady)} held steady'}.'
            '${early ? ' An early check, from your first few weeks.' : ''}';
      case 'warning':
        // How long the strain has run: the nights two areas have been off
        // (a warning starts after 7), or since the warning began if longer.
        final since = DateTime.tryParse(data['since'] as String? ?? '');
        final until = DateTime.tryParse(evaluatedDay);
        final strainedDays =
            ((data['state'] as Map?)?['strainedDays'] as num? ?? 0).toInt();
        final days = [
          strainedDays,
          if (since != null && until != null)
            until.difference(since).inDays + 1,
        ].reduce((a, b) => a > b ? a : b);
        title = days < 2
            ? 'Signs of a slide'
            : 'Signs of a slide for $days days';
        body =
            '${_join(strained.toList())} ${strained.length == 1 ? 'has' : 'have'} '
            'been off your normal'
            '${strainedDays >= 7 ? ', and it\'s held for over a week' : ' by a lot'}.';
      default:
        title = 'You\'re in your normal range';
        body = early
            ? 'Your last week looks like your first few. An early check: '
                  'it gets sharper as Vivordo learns your normal.'
            : 'Your last 2 weeks look like your usual. Checked last night.';
    }

    return BurnoutView(
      level: level,
      title: title,
      body: body,
      areas: list,
      drivers: drivers,
      suggestions: level == 'warning' || level == 'watch'
          ? _suggestions(driverNames, strained)
          : const [],
      learningProgress: progress,
      early: early,
    );
  }
}

String _join(List<String> words) => words.length < 2
    ? words.join()
    : '${words.sublist(0, words.length - 1).join(', ')} and ${words.last}';

String _hoursMinutes(num minutes) => hoursMinutes(minutes / 60);

({String now, String? usual, bool rising})? _driverText(Map d) {
  final recent = d['recent'] as num?;
  final usual = d['usual'] as num?;
  if (recent == null || usual == null) return null;
  final text = switch (d['name']) {
    'sleepHours' => (
      'Sleep ${_hoursMinutes(recent * 60)} a night',
      _hoursMinutes(usual * 60),
    ),
    'restingHeartRate' => (
      'Resting heart rate ${recent.round()} bpm',
      '${usual.round()} bpm',
    ),
    'hrv' => ('HRV ${recent.round()} ms', '${usual.round()} ms'),
    // Counts over the recent window: 2 weeks, or 1 in an early check.
    'shortNights' => (
      '${recent.round()} nights under 5 hours',
      '${usual < .5 ? 'none' : 'about ${usual.round()}'} in '
          '${(d['days'] as num? ?? 14) <= 7 ? 'a week' : '2 weeks'}',
    ),
    // The daily ratio of this week to the usual one.
    'trainingLoad' when usual > 0 => (
      'Training load about ${((recent / usual - 1) * 100).round()}% above your usual',
      null,
    ),
    'backToBack' => (
      '${recent.toStringAsFixed(1)} back-to-backs a day',
      usual.toStringAsFixed(1),
    ),
    'afterHoursMinutes' => (
      '${_hoursMinutes(recent)} after hours a day',
      _hoursMinutes(usual),
    ),
    _ => null,
  };
  if (text == null) return null;
  return (now: text.$1, usual: text.$2, rising: recent > usual);
}

List<String> _suggestions(Set<Object?> drivers, Set<String> strained) {
  final picks = [
    if (drivers.contains('trainingLoad'))
      'Take an easier week: swap one hard session for a walk',
    if (drivers.contains('afterHoursMinutes'))
      'Protect one evening this week from after-hours work',
    if (drivers.contains('backToBack'))
      'Add 15-minute gaps between tomorrow\'s events',
    if (drivers.contains('sleepHours') || drivers.contains('shortNights'))
      'Aim for your usual bedtime two nights in a row',
    if (drivers.contains('restingHeartRate') || drivers.contains('hrv'))
      'Keep tomorrow\'s workout easy',
    if (strained.contains('Mood'))
      'Make time for one thing you enjoy this week',
    if (strained.contains('Effort'))
      'Move one priority that can wait to next week',
    // Only what fits what's off: no catch-all tip.
    if (strained.contains('Capacity'))
      'Keep tomorrow lighter while your energy is low',
  ];
  return picks.take(3).toList();
}
