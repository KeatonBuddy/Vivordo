import AppIntents
import SwiftUI
import WidgetKit

@main
struct VivordoWatchComplicationsBundle: WidgetBundle {
  var body: some Widget {
    CapacityComplication()
    if #available(watchOS 26.0, *) {
      ResetControl()
    }
  }
}

/// Take a minute, as a button for the Smart Stack, Control Centre and the
/// Action button.
@available(watchOS 26.0, *)
struct ResetControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "VivordoReset") {
      ControlWidgetButton(action: StartResetIntent()) {
        Label("Take a minute", systemImage: "wind")
      }
    }
    .displayName("Take a minute")
    .description("One minute of guided breathing.")
  }
}

struct CapacityEntry: TimelineEntry {
  let date: Date
  let snapshot: WatchSnapshot?
  /// Raised in the minutes before something on the plan, so the Smart Stack
  /// brings the card up when what it takes matters.
  var relevance: TimelineEntryRelevance? = nil
}

struct CapacityProvider: TimelineProvider {
  func placeholder(in context: Context) -> CapacityEntry {
    CapacityEntry(date: .now, snapshot: nil)
  }

  func getSnapshot(in context: Context, completion: @escaping (CapacityEntry) -> Void) {
    completion(CapacityEntry(date: .now, snapshot: WatchSnapshot.load()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<CapacityEntry>) -> Void) {
    // The watch app reloads these the moment the phone sends a new snapshot;
    // this is the fallback for a day change with nothing new from the phone.
    let now = Date.now
    let snapshot = WatchSnapshot.load(now: now)
    // Live Capacity steps down as today's plan happens, so the face moves
    // between the phone's updates.
    let steps = (snapshot?.capacityLeftSteps ?? []).prefix(24).map {
      CapacityEntry(date: $0, snapshot: WatchSnapshot.load(now: $0))
    }
    // A quarter of an hour before each thing still ahead (six at most).
    let lead: TimeInterval = 15 * 60
    let before = (snapshot?.dayItems ?? []).compactMap(\.start)
      .map { $0.addingTimeInterval(-lead) }.filter { $0 > now }.prefix(6)
      .map {
        CapacityEntry(date: $0, snapshot: WatchSnapshot.load(now: $0),
                      relevance: TimelineEntryRelevance(score: 80, duration: lead))
      }
    // Midnight drops yesterday's live Capacity even if no reload runs.
    let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(24 * 60 * 60))
    let entries = ([CapacityEntry(date: now, snapshot: snapshot)] + steps + before
                     + [CapacityEntry(date: midnight, snapshot: WatchSnapshot.load(now: midnight))])
      .sorted { $0.date < $1.date }
    completion(Timeline(entries: entries,
                        policy: .after(now.addingTimeInterval(30 * 60))))
  }
}

struct CapacityComplication: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "VivordoCapacity", provider: CapacityProvider()) { entry in
      CapacityComplicationView(entry: entry)
        .containerBackground(for: .widget) { Color.clear }
    }
    .configurationDisplayName("Capacity")
    .description("How much of today's Capacity is left, and what's left by tonight.")
    .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
  }
}

struct CapacityComplicationView: View {
  @Environment(\.widgetFamily) private var family
  let entry: CapacityEntry

  /// Live during the day: what's left of this morning's Capacity.
  private var left: Int? { entry.snapshot?.capacityLeft }
  private var capacity: Int? { left ?? entry.snapshot?.capacityScore }
  private var capacityRange: Double { Double(max(entry.snapshot?.capacityMorning ?? 100, 1)) }
  private var tonight: String? {
    entry.snapshot?.capacityByTonight.map { $0 < 0 ? "Short by \(-$0)" : "\($0) by tonight" }
  }
  private var demand: Int? { entry.snapshot?.demand }

  var body: some View {
    switch family {
    case .accessoryCircular:
      Gauge(value: Double(capacity ?? 0), in: 0...(left == nil ? 100 : capacityRange)) {
        Text(left == nil ? "Capacity" : "left")
      } currentValueLabel: {
        Text(capacity.map(String.init) ?? "–")
          .font(.system(.title3, design: .rounded).weight(.bold))
      }
      .gaugeStyle(.accessoryCircularCapacity)
      .tint(WatchPalette.capacity)
      .widgetAccentable()
    case .accessoryCorner:
      Text(capacity.map(String.init) ?? "–")
        .font(.system(.title2, design: .rounded).weight(.bold))
        .widgetCurvesContent()
        .widgetLabel {
          if left != nil, let tonight {
            Text(tonight)
          } else {
            Gauge(value: Double(demand ?? 0), in: 0...100) {
              Text("Demand")
            }
            .tint(WatchPalette.demand)
          }
        }
    case .accessoryRectangular:
      if let left, let s = entry.snapshot, let spent = s.capacitySpent, let booked = s.capacityBooked,
         let free = s.capacityByTonight {
        // Live: what's left and by tonight, what's next and what it takes,
        // and the day as one bar.
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(left) left").font(.headline).foregroundStyle(WatchPalette.capacity).widgetAccentable()
            Text("· \(tonight ?? "")").font(.caption).lineLimit(1).minimumScaleFactor(0.7)
          }
          if let next = s.dayItems.first(where: { ($0.start ?? .distantPast) > entry.date }), let start = next.start {
            Text("\(start, format: .dateTime.hour().minute()) \(next.title)\(next.cost > 0 ? " −\(next.cost)" : "")")
              .font(.caption).lineLimit(1)
          } else {
            Text("Started at \(s.capacityMorning ?? left)").font(.caption)
          }
          DayStrip(spent: spent, booked: booked, free: free, height: 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
      HStack(spacing: 8) {
        ScoreRing(value: capacity, color: WatchPalette.capacity, lineWidth: 6)
          .frame(width: 44, height: 44)
        VStack(alignment: .leading, spacing: 1) {
          Text(capacityLabel)
            .font(.headline)
            .foregroundStyle(WatchPalette.capacity)
            .widgetAccentable()
          Text(left == nil ? "Demand \(demand.map(String.init) ?? "–")" : tonight ?? "")
            .font(.caption)
          if let morning = entry.snapshot?.capacityMorning, left != nil {
            Text("Started at \(morning)")
              .font(.caption)
          }
        }
        Spacer(minLength: 0)
      }
      }
    default:
      if let left, let tonight {
        // The inline slot is narrow: drop words until it fits.
        ViewThatFits {
          Text("Capacity \(left) left · \(tonight)")
          Text("\(left) left · \(tonight)")
          Text("Capacity \(left) left")
        }
      } else {
        Text("Capacity \(capacity.map(String.init) ?? "–") · Demand \(demand.map(String.init) ?? "–")")
      }
    }
  }

  private var capacityLabel: String {
    if let left { return "\(left) left" }
    guard let label = entry.snapshot?.capacityLabel, !label.isEmpty, capacity != nil else {
      return "Capacity"
    }
    return label.capitalized
  }
}
