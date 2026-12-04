/// What Home's "Worth knowing" card shows, most pressing first.
enum WorthKnowing { burnout, pattern, mood, evening }

/// The one thing worth knowing now, or null when nothing stands out and
/// the everyday insights show instead. Setup comes before all of these
/// (FinishSetupCard). [burnoutLevel] is the check's "watch" or "warning";
/// [patternToday]: an event today usually moves your heart rate;
/// [evening]: the day has wrapped up and tomorrow has a plan.
WorthKnowing? rankWorthKnowing({
  required String? burnoutLevel,
  required bool patternToday,
  required bool moodLogged,
  required bool evening,
}) => burnoutLevel == 'watch' || burnoutLevel == 'warning'
    ? WorthKnowing.burnout
    : patternToday
    ? WorthKnowing.pattern
    : !moodLogged
    ? WorthKnowing.mood
    : evening
    ? WorthKnowing.evening
    : null;
