/// HRV comes in kinds that can't be compared or converted: Apple Health's
/// daytime SDNN and each wearable's overnight RMSSD. Anything that compares
/// HRV across days uses readings of a single kind.
/// Mirrors functions/hrv.js. The connected wearable first, then Apple Health.
const hrvKinds = ['rmssd:whoop', 'rmssd:fitbit', 'sdnn'];

/// A day's HRV readings keyed by kind, e.g. {'rmssd:whoop': 44, 'sdnn': 61}.
Map<String, double> hrvReadings(Map<String, dynamic>? data) {
  double? average(Object? metric) {
    final value = metric is Map ? metric['avg'] : null;
    return value is num && value.isFinite && value > 0
        ? value.toDouble()
        : null;
  }

  final rmssd = data?['hrv_rmssd'];
  final kind = 'rmssd:${rmssd is Map ? rmssd['source'] : null}';
  final rmssdValue = average(rmssd);
  final sdnnValue = average(data?['hrv']);
  return {
    if (hrvKinds.contains(kind) && rmssdValue != null) kind: rmssdValue,
    'sdnn': ?sdnnValue,
  };
}

/// The device behind a kind: "WHOOP", "Fitbit", or Apple Watch for SDNN.
String hrvDevice(String kind) => switch (kind) {
  'rmssd:whoop' => 'WHOOP',
  'rmssd:fitbit' => 'Fitbit',
  _ => 'Apple Watch',
};

/// When a kind is measured: wearables overnight, Apple Watch in the day.
String hrvWhen(String kind) =>
    kind == 'sdnn' ? 'daytime readings' : 'overnight';

/// Your normal HRV on [day]: the median of [days] (one kind) in the 90
/// days before it, once there are 7, as functions/capacity.js works it out
/// for Capacity.
double? hrvNormal(Map<DateTime, double> days, DateTime day) {
  final from = day.subtract(const Duration(days: 90));
  final values =
      days.entries
          .where((e) => e.key.isBefore(day) && !e.key.isBefore(from))
          .map((e) => e.value)
          .toList()
        ..sort();
  if (values.length < 7) return null;
  final mid = values.length ~/ 2;
  return values.length.isOdd
      ? values[mid]
      : (values[mid - 1] + values[mid]) / 2;
}

/// "above", "about" or "below": within 5% of [normal] is about, the same
/// cut Home's Capacity card uses (capacityInputs).
String hrvVersus(double value, double normal) => value > normal * 1.05
    ? 'above'
    : value < normal * .95
    ? 'below'
    : 'about';
