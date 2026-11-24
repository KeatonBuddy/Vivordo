import ActivityKit
import Foundation

struct WorkoutActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    var title: String
    var exerciseCount: Int
    var status: String
  }

  var startedAt: Date
}

/// My Day's Capacity left with today's timed plan (CapacityLiveActivity).
/// Here, not in a file of its own, because this file is already in both
/// the app and the widget extension.
struct CapacityActivityAttributes: ActivityAttributes {
  struct Block: Codable, Hashable {
    var title: String
    var start: Date
    var end: Date
    /// How draining: "rest", "light", "moderate" or "heavy" (capacityBlocks
    /// in day_effort.dart).
    var level: String
  }

  struct ContentState: Codable, Hashable {
    var left: Int
    var morning: Int
    /// Below 0: the plan asks for more than is left.
    var byTonight: Int
    var blocks: [Block]

    /// What's on at [date], else what's next.
    func upNext(at date: Date) -> Block? {
      blocks.first { $0.end > date }
    }

    /// When the card next reads differently: a block starting or ending.
    /// The activity goes stale then, which redraws it once without the app.
    func nextChange(after date: Date) -> Date? {
      blocks.flatMap { [$0.start, $0.end] }.filter { $0 > date }.min()
    }

    /// The timeline's span: 8 to 6, widened in whole hours to fit the plan.
    func span(on date: Date) -> ClosedRange<Date> {
      let calendar = Calendar.current
      let day = calendar.startOfDay(for: date)
      let hour = { (h: Int) in day.addingTimeInterval(Double(h) * 3_600) }
      let first = blocks.map(\.start).min().map { calendar.component(.hour, from: max($0, day)) } ?? 8
      let last = blocks.map(\.end).max().map { end -> Int in
        let capped = min(end, hour(24))
        return Int((capped.timeIntervalSince(day) / 3_600).rounded(.up))
      } ?? 18
      return hour(min(first, 8))...hour(max(last, 18))
    }
  }

  /// yyyy-MM-dd, so tomorrow's first update replaces today's card.
  var day: String
}
