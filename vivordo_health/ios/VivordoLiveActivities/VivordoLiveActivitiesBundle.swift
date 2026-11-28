import AppIntents
import SwiftUI
import WidgetKit

@main
struct VivordoLiveActivitiesBundle: WidgetBundle {
  var body: some Widget {
    StressScoreWidget()
    CapacityWidget()
    FitnessRingWidget()
    CalendarWidget()
    TodayAgendaWidget()
    MoodWidget()
    if #available(iOS 27.0, *) {
      DayDashboardWidget()
    }
    WorkoutLiveActivity()
    CapacityLiveActivity()
  }
}

private enum VivordoWidgetData {
  static let suite = "group.com.vivordo.health"
  static let defaults: UserDefaults = UserDefaults(suiteName: suite) ?? .standard

  static func integer(_ key: String, fallback: Int) -> Int {
    guard defaults.object(forKey: key) != nil else { return fallback }
    return defaults.integer(forKey: key)
  }

  /// When My Day's live Capacity steps down today (what's left now, then as
  /// the plan happens); empty when the app hasn't sent one for [date]'s day.
  static func capacityLeftPath(for date: Date) -> [(at: Date, left: Int)] {
    guard defaults.string(forKey: "capacityLeftDay") == VivordoCalendarDates.dayKey(for: date),
          let times = defaults.array(forKey: "capacityLeftTimes") as? [NSNumber],
          let values = defaults.array(forKey: "capacityLeftValues") as? [NSNumber],
          !times.isEmpty, times.count == values.count else { return [] }
    return zip(times, values).map {
      (Date(timeIntervalSince1970: $0.0.doubleValue / 1_000), $0.1.intValue)
    }
  }
}

/// My Day's live Capacity at a moment: what's left of this morning's, and
/// what's left by tonight if the plan happens (below 0: short).
private struct CapacityLeftValue {
  let left: Int
  let morning: Int
  let byTonight: Int

  static func at(_ date: Date) -> CapacityLeftValue? {
    let path = VivordoWidgetData.capacityLeftPath(for: date)
    guard let point = path.last(where: { $0.at <= date }) ?? path.first else { return nil }
    let morning = VivordoWidgetData.integer("capacityLeftMorning", fallback: 0)
    guard morning > 0 else { return nil }
    return CapacityLeftValue(
      left: max(0, point.left),
      morning: morning,
      byTonight: VivordoWidgetData.integer("capacityByTonight", fallback: 0)
    )
  }

  var tonight: String { byTonight < 0 ? "Short by \(-byTonight)" : "\(byTonight) by tonight" }
  var tonightColor: Color { byTonight < 0 ? VivordoWidgetPalette.amber : VivordoWidgetPalette.mint }
  var share: Double { Double(left) / Double(max(morning, 1)) }
}

private struct VivordoWidgetEntry: TimelineEntry {
  let date: Date
  let stress: Int
  let capacity: Int
  let capacityDelta: Int
  // "high", "moderate" or "low" (functions/capacity.js), and a note while
  // Capacity is waiting for sleep.
  let capacityLabel: String
  let capacityNote: String
  let steps: Int
  let stepsGoal: Int
  let calories: Int
  let caloriesGoal: Int
  let exerciseMinutes: Int
  let exerciseGoal: Int
  // False when the app has not published today, so yesterday's numbers and
  // "no reading" zeros are not shown as today's values.
  let hasMetrics: Bool
  let hasStress: Bool
  let hasCapacity: Bool
  let capacityLeft: CapacityLeftValue?
  let updatedAt: Date?

  static func current(date: Date = .now) -> VivordoWidgetEntry {
    let defaults = VivordoWidgetData.defaults
    let fresh = defaults.string(forKey: "dashboardMetricsDay") == VivordoCalendarDates.dayKey(for: date)
    return VivordoWidgetEntry(
      date: date,
      stress: VivordoWidgetData.integer("stressScore", fallback: 0),
      capacity: VivordoWidgetData.integer("capacityScore", fallback: 0),
      capacityDelta: VivordoWidgetData.integer("capacityDelta", fallback: 0),
      capacityLabel: defaults.string(forKey: "capacityLabel") ?? "",
      capacityNote: defaults.string(forKey: "capacityNote") ?? "",
      steps: VivordoWidgetData.integer("steps", fallback: 0),
      stepsGoal: max(VivordoWidgetData.integer("stepsGoal", fallback: 10_000), 1),
      calories: VivordoWidgetData.integer("activeCalories", fallback: 0),
      caloriesGoal: max(VivordoWidgetData.integer("activeCaloriesGoal", fallback: 700), 1),
      exerciseMinutes: VivordoWidgetData.integer("exerciseMinutes", fallback: 0),
      exerciseGoal: max(VivordoWidgetData.integer("exerciseGoal", fallback: 40), 1),
      hasMetrics: fresh,
      hasStress: fresh && defaults.bool(forKey: "dashboardHasStress"),
      // Capacity arrives on its own (the app listens to the server's score),
      // so it carries its own day.
      hasCapacity: defaults.string(forKey: "capacityDay") == VivordoCalendarDates.dayKey(for: date)
        && defaults.bool(forKey: "dashboardHasCapacity"),
      capacityLeft: .at(date),
      updatedAt: defaults.double(forKey: "dashboardMetricsUpdatedAt") > 0
        ? Date(timeIntervalSince1970: defaults.double(forKey: "dashboardMetricsUpdatedAt") / 1_000)
        : nil
    )
  }
}

private struct VivordoWidgetProvider: TimelineProvider {
  func placeholder(in context: Context) -> VivordoWidgetEntry {
    VivordoWidgetEntry(
      date: .now,
      stress: 34,
      capacity: 81,
      capacityDelta: 6,
      capacityLabel: "high",
      capacityNote: "",
      steps: 7_200,
      stepsGoal: 10_000,
      calories: 420,
      caloriesGoal: 700,
      exerciseMinutes: 28,
      exerciseGoal: 40,
      hasMetrics: true,
      hasStress: true,
      hasCapacity: true,
      capacityLeft: CapacityLeftValue(left: 41, morning: 72, byTonight: 18),
      updatedAt: .now
    )
  }

  func getSnapshot(in context: Context, completion: @escaping (VivordoWidgetEntry) -> Void) {
    completion(context.isPreview ? placeholder(in: context) : .current())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<VivordoWidgetEntry>) -> Void) {
    // The midnight entry blanks yesterday's numbers even if no reload runs.
    let now = Date.now
    let midnight = VivordoCalendarDates.calendar.date(
      byAdding: .day, value: 1, to: VivordoCalendarDates.calendar.startOfDay(for: now)
    ) ?? now
    // Live Capacity steps down as today's plan happens, so it moves between
    // the app's updates.
    let steps = VivordoWidgetData.capacityLeftPath(for: now)
      .map(\.at).filter { $0 > now && $0 < midnight }
    completion(Timeline(entries: [.current(date: now)] + steps.map { .current(date: $0) }
                          + [.current(date: midnight)],
                        policy: .after(now.addingTimeInterval(15 * 60))))
  }
}

private enum VivordoWidgetPalette {
  static let purple = Color(red: 0.34, green: 0.26, blue: 0.93)
  static let darkModePurple = Color(red: 0.69, green: 0.62, blue: 1.00)
  static let blue = Color(red: 0.20, green: 0.45, blue: 0.98)
  static let coral = Color(red: 1.00, green: 0.39, blue: 0.36)
  static let mint = Color(red: 0.31, green: 0.82, blue: 0.68)
  static let amber = Color(red: 0.94, green: 0.62, blue: 0.15)
  // Brand purple, lightened in dark mode so text and marks stay legible.
  static let accent = Color(uiColor: UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor(red: 0.69, green: 0.62, blue: 1.00, alpha: 1)
      : UIColor(red: 0.34, green: 0.26, blue: 0.93, alpha: 1)
  })
  static let ink = Color.primary
  static let secondary = Color.secondary
  static let track = Color.primary.opacity(0.10)
}

private struct VivordoWidgetBackground: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ZStack {
      if colorScheme == .dark {
        Color(red: 0.055, green: 0.050, blue: 0.085)
      } else {
        Color.white
      }
      RadialGradient(
        colors: [
          (colorScheme == .dark
            ? VivordoWidgetPalette.darkModePurple.opacity(0.20)
            : VivordoWidgetPalette.purple.opacity(0.08)),
          .clear,
        ],
        center: .topLeading,
        startRadius: 4,
        endRadius: 220
      )
    }
  }
}

private struct VivordoMark: Shape {
  // Outline traced from the app icon (AppIcon 1024px), as x, y pairs
  // normalised to the mark's bounding box. `corners` are the sharp leaf tips;
  // every other point is a smoothing control point.
  private static let aspect: CGFloat = 1.2520
  private static let leaves: [(corners: Set<Int>, points: [CGFloat])] = [
    (
      corners: [0, 16],
      points: [
      0.0016, 0, 0.0442, 0.002, 0.0753, 0.0102, 0.1457, 0.0389, 0.2128, 0.082, 0.2848, 0.1496,
      0.3388, 0.2213, 0.3732, 0.2848, 0.4026, 0.3668, 0.4321, 0.4775, 0.4615, 0.5697, 0.4975,
      0.6537, 0.527, 0.7049, 0.5728, 0.7664, 0.6105, 0.8033, 0.653, 0.8381, 0.7447, 0.8996,
      0.7005, 0.9467, 0.6399, 0.9836, 0.5827, 1, 0.5221, 1, 0.4828, 0.9918, 0.4354, 0.9734,
      0.3764, 0.9385, 0.3322, 0.9037, 0.2586, 0.8299, 0.1849, 0.7357, 0.1277, 0.6455, 0.0917,
      0.5697, 0.0622, 0.4877, 0.054, 0.4488, 0.0475, 0.4344, 0.0262, 0.334, 0.0115, 0.2316,
      0.0098, 0.1947, 0.0049, 0.168, 0, 0.0553
      ]
    ),
    (
      corners: [1],
      points: [
      0.9771, 0, 0.9951, 0.002, 1, 0.0451, 0.9984, 0.1619, 0.9902, 0.2377, 0.9771, 0.3135,
      0.9624, 0.373, 0.9345, 0.4549, 0.9051, 0.5205, 0.8691, 0.5799, 0.8249, 0.6393, 0.7856,
      0.6844, 0.73, 0.7377, 0.7021, 0.7561, 0.6809, 0.7643, 0.6694, 0.7643, 0.6481, 0.7561,
      0.6187, 0.7377, 0.581, 0.7029, 0.5516, 0.6639, 0.5368, 0.6373, 0.527, 0.6025, 0.527,
      0.5861, 0.5368, 0.5287, 0.5581, 0.4426, 0.5794, 0.3791, 0.6105, 0.3053, 0.6465, 0.2398,
      0.6661, 0.2111, 0.7169, 0.1475, 0.7643, 0.1025, 0.7987, 0.0758, 0.8609, 0.0389, 0.9296,
      0.0102
      ]
    ),
  ]

  func path(in rect: CGRect) -> Path {
    // Aspect-fit so the mark is never stretched or slanted by its frame.
    let width = min(rect.width, rect.height * Self.aspect)
    let height = width / Self.aspect
    let originX = rect.midX - width / 2
    let originY = rect.midY - height / 2
    var path = Path()
    for leaf in Self.leaves {
      let points = stride(from: 0, to: leaf.points.count, by: 2).map {
        CGPoint(x: originX + leaf.points[$0] * width, y: originY + leaf.points[$0 + 1] * height)
      }
      let count = points.count
      func mid(_ i: Int) -> CGPoint {
        let a = points[i], b = points[(i + 1) % count]
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
      }
      path.move(to: mid(count - 1))
      for i in 0..<count {
        if leaf.corners.contains(i) {
          path.addLine(to: points[i])
          path.addLine(to: mid(i))
        } else {
          path.addQuadCurve(to: mid(i), control: points[i])
        }
      }
      path.closeSubpath()
    }
    return path
  }
}

private func vivordoTime(_ date: Date) -> String {
  date.formatted(date: .omitted, time: .shortened)
}

private func vivordoDuration(_ seconds: TimeInterval) -> String {
  let minutes = max(0, Int(seconds / 60))
  return minutes >= 60 ? "\(minutes / 60)h\(minutes % 60 == 0 ? "" : " \(minutes % 60)m")" : "\(minutes)m"
}

private extension VivordoWidgetEntry {
  // Same bands and labels as homeStressLevel in the app.
  var stressState: (label: String, color: Color)? {
    guard hasStress else { return nil }
    switch stress {
    case ..<30: return ("Low", VivordoWidgetPalette.mint)
    case ..<60: return ("Moderate", VivordoWidgetPalette.mint)
    case ..<80: return ("Elevated", VivordoWidgetPalette.amber)
    default: return ("High", VivordoWidgetPalette.coral)
    }
  }

  var capacityState: (label: String, color: Color)? {
    guard hasCapacity else { return nil }
    switch capacityLabel {
    case "high": return ("High", VivordoWidgetPalette.mint)
    case "low": return ("Low", VivordoWidgetPalette.coral)
    default: return ("Moderate", VivordoWidgetPalette.amber)
    }
  }

  var updatedText: String {
    updatedAt.map { "Updated \(vivordoTime($0))" } ?? "Updated today"
  }
}

private struct ScoreSmallView: View {
  let title: String
  let score: Int?
  let state: (label: String, color: Color)?
  let footnote: String
  /// The arc's fill; score / 100 when not given.
  var progress: Double? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      HStack(spacing: 10) {
        Text(score.map { "\($0)" } ?? "—")
          .font(.system(size: 44, weight: .semibold, design: .rounded))
          .foregroundStyle(score == nil ? .tertiary : .primary)
          .contentTransition(.numericText())
          .minimumScaleFactor(0.6)
          .lineLimit(1)
        if let score, let state {
          FitnessArc(progress: progress ?? Double(score) / 100, color: state.color, lineWidth: 6)
            .frame(width: 42, height: 42)
        }
      }
      .padding(.top, 6)
      if let state {
        Text(state.label)
          .font(.caption.weight(.semibold))
          .lineLimit(1)
          .padding(.horizontal, 10)
          .padding(.vertical, 3)
          .background(state.color.opacity(0.22), in: Capsule())
          .padding(.top, 8)
      } else {
        Text("No reading today")
          .font(.subheadline.weight(.semibold))
          .padding(.top, 8)
      }
      Spacer(minLength: 4)
      Text(footnote)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(16)
    .accessibilityElement(children: .combine)
  }
}

private struct StressScoreWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: VivordoWidgetEntry

  private var footnote: String {
    guard entry.hasStress else { return "Open Vivordo to update" }
    return entry.stress >= 60 ? "Try a 2-minute reset" : entry.updatedText
  }

  var body: some View {
    Group {
      switch family {
      case .accessoryCircular:
        StressGaugeView(entry: entry)
      case .accessoryInline:
        Text(entry.stressState.map { "Stress \(entry.stress) · \($0.label)" } ?? "Stress —")
      default:
        ScoreSmallView(
          title: "Stress",
          score: entry.hasStress ? entry.stress : nil,
          state: entry.stressState,
          footnote: footnote
        )
      }
    }
    .widgetURL(URL(string: "com.vivordo.health://widget/home"))
  }
}

private struct StressGaugeView: View {
  let entry: VivordoWidgetEntry

  var body: some View {
    Gauge(value: Double(entry.hasStress ? entry.stress : 0), in: 0...100) {
      // The label sits in the ring's bottom gap, which only fits a glyph.
      VivordoMark()
        .fill(.primary)
        .frame(width: 14, height: 11)
        .accessibilityLabel("Stress")
    } currentValueLabel: {
      Text(entry.hasStress ? "\(entry.stress)" : "—")
    }
    .gaugeStyle(.accessoryCircular)
    .tint(entry.stressState?.color ?? .gray)
  }
}

private struct CapacityWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: VivordoWidgetEntry

  private var footnote: String {
    guard entry.hasCapacity else { return "Open Vivordo to update" }
    if !entry.capacityNote.isEmpty { return entry.capacityNote }
    if entry.capacityDelta == 0 { return entry.updatedText }
    return entry.capacityDelta > 0
      ? "↑ \(entry.capacityDelta) from yesterday"
      : "↓ \(abs(entry.capacityDelta)) from yesterday"
  }

  var body: some View {
    Group {
      switch family {
      case .accessoryCircular:
        CapacityGaugeView(entry: entry)
      case .accessoryRectangular:
        CapacityRectangularView(entry: entry)
      case .accessoryInline:
        if let live = entry.capacityLeft {
          // The inline slot is narrow: drop words until it fits.
          ViewThatFits {
            Text("Capacity \(live.left) left · \(live.tonight)")
            Text("\(live.left) left · \(live.tonight)")
            Text("Capacity \(live.left) left")
          }
        } else {
          Text(entry.hasCapacity ? "Capacity \(entry.capacity)" : "Capacity —")
        }
      default:
        // During the day, what's left of this morning's Capacity.
        if let live = entry.capacityLeft {
          ScoreSmallView(
            title: "Capacity left",
            score: live.left,
            state: (live.tonight, live.tonightColor),
            footnote: "started at \(live.morning)",
            progress: live.share
          )
        } else {
          ScoreSmallView(
            title: "Capacity",
            score: entry.hasCapacity ? entry.capacity : nil,
            state: entry.capacityState,
            footnote: footnote
          )
        }
      }
    }
    .widgetURL(URL(string: "com.vivordo.health://widget/capacity"))
  }
}

private struct CapacityGaugeView: View {
  let entry: VivordoWidgetEntry

  var body: some View {
    let live = entry.capacityLeft
    Gauge(
      value: Double(live?.left ?? (entry.hasCapacity ? entry.capacity : 0)),
      in: 0...Double(max(live?.morning ?? 100, 1))
    ) {
      Text(live == nil ? "" : "left")
    } currentValueLabel: {
      Text(live.map { "\($0.left)" } ?? (entry.hasCapacity ? "\(entry.capacity)" : "—"))
    }
    .gaugeStyle(.accessoryCircular)
    .accessibilityLabel(live.map { "Capacity \($0.left) left, started at \($0.morning), \($0.tonight)" }
      ?? "Capacity")
  }
}

private struct CapacityRectangularView: View {
  let entry: VivordoWidgetEntry

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      if let live = entry.capacityLeft {
        Text("Capacity · started at \(live.morning)")
          .font(.caption2)
          .foregroundStyle(.secondary)
        Text("\(live.left) left")
          .font(.headline)
          .contentTransition(.numericText())
        Text(live.tonight)
          .font(.caption2)
      } else {
        Text("Capacity")
          .font(.caption2)
          .foregroundStyle(.secondary)
        Text(entry.hasCapacity ? "\(entry.capacity)" : "—")
          .font(.headline)
        Text(entry.hasCapacity ? entry.capacityState?.label ?? "" : "Open Vivordo")
          .font(.caption2)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

private struct ProgressBar: View {
  let progress: Double
  let color: Color

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(color.opacity(0.15))
        Capsule()
          .fill(color)
          .frame(width: proxy.size.width * min(max(progress, 0), 1))
          .widgetAccentable()
      }
    }
    .frame(height: 5)
  }
}

private struct FitnessRingWidgetView: View {
  let entry: VivordoWidgetEntry

  private func progress(_ value: Int, _ goal: Int) -> Double {
    entry.hasMetrics ? Double(value) / Double(goal) : 0
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Activity")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(entry.hasMetrics ? entry.steps.formatted() : "—")
        .font(.system(size: 28, weight: .semibold, design: .rounded))
        .foregroundStyle(entry.hasMetrics ? .primary : .tertiary)
        .minimumScaleFactor(0.6)
        .lineLimit(1)
        .padding(.top, 4)
      Text("of \(entry.stepsGoal.formatted()) steps")
        .font(.caption2)
        .foregroundStyle(.secondary)
      ProgressBar(progress: progress(entry.steps, entry.stepsGoal), color: VivordoWidgetPalette.purple)
        .padding(.top, 6)
      HStack {
        // "—" like steps until today's numbers arrive, never a false 0.
        Text("\(entry.hasMetrics ? entry.calories.formatted() : "—") / \(entry.caloriesGoal) cal")
        Spacer(minLength: 4)
        Text("\(entry.hasMetrics ? entry.exerciseMinutes.formatted() : "—") / \(entry.exerciseGoal) min")
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .padding(.top, 8)
      HStack(spacing: 6) {
        ProgressBar(progress: progress(entry.calories, entry.caloriesGoal), color: VivordoWidgetPalette.coral)
        ProgressBar(progress: progress(entry.exerciseMinutes, entry.exerciseGoal), color: VivordoWidgetPalette.mint)
      }
      .padding(.top, 4)
      Spacer(minLength: 4)
      Text(entry.hasMetrics ? entry.updatedAt.map { "As of \(vivordoTime($0))" } ?? "Today" : "Open Vivordo to update")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(14)
    .accessibilityElement(children: .combine)
    .widgetURL(URL(string: "com.vivordo.health://widget/fitness"))
  }
}

private struct FitnessArc: View {
  let progress: Double
  let color: Color
  let lineWidth: CGFloat

  var body: some View {
    ZStack {
      Circle().stroke(color.opacity(0.10), lineWidth: lineWidth)
      Circle()
        .trim(from: 0, to: min(max(progress, 0), 1))
        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        .rotationEffect(.degrees(-90))
        .widgetAccentable()
    }
  }
}

private struct VivordoCalendarEvent: Identifiable {
  let title: String
  let start: Date
  let end: Date
  let isAllDay: Bool
  let kind: String

  var id: String { "\(title)|\(start.timeIntervalSince1970)" }

  static func current(key: String = "calendarEvents") -> [VivordoCalendarEvent] {
    guard let rawEvents = VivordoWidgetData.defaults.array(forKey: key) as? [[String: Any]] else {
      return []
    }
    return rawEvents.compactMap { raw in
      guard let title = raw["title"] as? String,
            let startValue = raw["startAt"] as? NSNumber else {
        return nil
      }
      let endValue = raw["endAt"] as? NSNumber
      let start = Date(timeIntervalSince1970: startValue.doubleValue / 1_000)
      let end = Date(timeIntervalSince1970: (endValue?.doubleValue ?? startValue.doubleValue) / 1_000)
      return VivordoCalendarEvent(
        title: title,
        start: start,
        end: end,
        isAllDay: raw["isAllDay"] as? Bool ?? false,
        kind: raw["kind"] as? String ?? "calendar"
      )
    }
    .sorted { $0.start < $1.start }
  }
}

private enum VivordoCalendarDates {
  static var calendar: Calendar { Calendar.autoupdatingCurrent }

  static func dayKey(for date: Date) -> String {
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    return String(
      format: "%04d-%02d-%02d",
      components.year ?? 0,
      components.month ?? 0,
      components.day ?? 0
    )
  }

  static func currentWeek(now: Date = .now) -> [Date] {
    let startOfToday = calendar.startOfDay(for: now)
    let weekday = calendar.component(.weekday, from: startOfToday)
    let daysFromMonday = (weekday + 5) % 7
    let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfToday) ?? startOfToday
    return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: monday) }
  }
}

struct SelectVivordoCalendarDayIntent: AppIntent {
  static var title: LocalizedStringResource = "Select calendar day"
  static var description = IntentDescription("Shows events for the selected day in the Vivordo calendar widget.")
  static var openAppWhenRun = false

  @Parameter(title: "Day")
  var dayKey: String

  init() {}

  init(dayKey: String) {
    self.dayKey = dayKey
  }

  func perform() async throws -> some IntentResult {
    VivordoWidgetData.defaults.set(dayKey, forKey: "calendarSelectedDay")
    VivordoWidgetData.defaults.set(Date().timeIntervalSince1970, forKey: "calendarSelectedAt")
    WidgetCenter.shared.reloadTimelines(ofKind: "VivordoCalendar")
    return .result()
  }
}

private struct VivordoCalendarEntry: TimelineEntry {
  // How long a tapped day stays selected before the widget returns to today.
  static let selectionLifetime: TimeInterval = 10 * 60

  let date: Date
  let weekDates: [Date]
  let selectedDate: Date
  let events: [VivordoCalendarEvent]
  let connected: Bool

  static func current(date: Date = .now) -> VivordoCalendarEntry {
    let weekDates = VivordoCalendarDates.currentWeek(now: date)
    let selectedAt = Date(timeIntervalSince1970: VivordoWidgetData.defaults.double(forKey: "calendarSelectedAt"))
    let selectionActive = date.timeIntervalSince(selectedAt) < selectionLifetime &&
      VivordoCalendarDates.calendar.isDate(selectedAt, inSameDayAs: date)
    let selectedKey = selectionActive ? VivordoWidgetData.defaults.string(forKey: "calendarSelectedDay") : nil
    let selectedDate = weekDates.first {
      VivordoCalendarDates.dayKey(for: $0) == selectedKey
    } ?? VivordoCalendarDates.calendar.startOfDay(for: date)
    return VivordoCalendarEntry(
      date: date,
      weekDates: weekDates,
      selectedDate: selectedDate,
      events: VivordoCalendarEvent.current(),
      connected: VivordoWidgetData.defaults.bool(forKey: "dashboardCalendarConnected")
    )
  }

  var selectedEvents: [VivordoCalendarEvent] {
    events.filter {
      VivordoCalendarDates.calendar.isDate($0.start, inSameDayAs: selectedDate) &&
        ($0.isAllDay || $0.end > date)
    }
  }

  /// Today's timed events that have not ended yet.
  var todayRemaining: [VivordoCalendarEvent] {
    events.filter {
      !$0.isAllDay && $0.end > date && VivordoCalendarDates.calendar.isDate($0.start, inSameDayAs: date)
    }
  }

  var availability: String {
    let upcoming = todayRemaining
    if let active = upcoming.first(where: { $0.start <= date }) {
      return "Busy until \(vivordoTime(active.end))"
    }
    if let next = upcoming.first { return "Free until \(vivordoTime(next.start))" }
    return "Free rest of today"
  }
}

private struct VivordoCalendarProvider: TimelineProvider {
  func placeholder(in context: Context) -> VivordoCalendarEntry {
    let now = Date.now
    let calendar = VivordoCalendarDates.calendar
    let morning = calendar.date(bySettingHour: 7, minute: 30, second: 0, of: now) ?? now
    let meeting = calendar.date(bySettingHour: 13, minute: 0, second: 0, of: now) ?? now
    return VivordoCalendarEntry(
      date: now,
      weekDates: VivordoCalendarDates.currentWeek(now: now),
      selectedDate: calendar.startOfDay(for: now),
      events: [
        VivordoCalendarEvent(
          title: "Morning Run",
          start: morning,
          end: morning.addingTimeInterval(45 * 60),
          isAllDay: false,
          kind: "running"
        ),
        VivordoCalendarEvent(
          title: "Team Meeting",
          start: meeting,
          end: meeting.addingTimeInterval(60 * 60),
          isAllDay: false,
          kind: "calendar"
        ),
      ],
      connected: true
    )
  }

  func getSnapshot(in context: Context, completion: @escaping (VivordoCalendarEntry) -> Void) {
    completion(context.isPreview ? placeholder(in: context) : .current())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<VivordoCalendarEntry>) -> Void) {
    let now = Date.now
    let calendar = VivordoCalendarDates.calendar
    let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
    let selectedAt = Date(timeIntervalSince1970: VivordoWidgetData.defaults.double(forKey: "calendarSelectedAt"))
    // Entries where the view changes: an event starts or ends, the tapped day
    // expires, and midnight.
    var dates = [now, midnight, selectedAt.addingTimeInterval(VivordoCalendarEntry.selectionLifetime)]
    dates += VivordoCalendarEvent.current().flatMap { [$0.start, $0.end] }
    let entries = Set(dates.filter { $0 >= now && $0 <= midnight }).sorted().map {
      VivordoCalendarEntry.current(date: $0)
    }
    completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60))))
  }
}

private func vivordoEventColor(_ kind: String) -> Color {
  switch kind {
  case "running": return .orange
  case "fitness": return VivordoWidgetPalette.coral
  case "sport": return VivordoWidgetPalette.mint
  default: return VivordoWidgetPalette.purple
  }
}

private struct CalendarWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: VivordoCalendarEntry

  private var calendar: Calendar { VivordoCalendarDates.calendar }
  private var isToday: Bool { calendar.isDate(entry.selectedDate, inSameDayAs: entry.date) }

  var body: some View {
    Group {
      if family == .accessoryRectangular {
        CalendarAccessoryView(entry: entry)
      } else {
        medium
      }
    }
    .widgetURL(URL(string: "com.vivordo.health://widget/calendar"))
  }

  private var header: String {
    let count = entry.selectedEvents.count
    if isToday { return entry.connected ? entry.availability : "Open Vivordo to sync" }
    return count == 0 ? "No events" : count == 1 ? "1 event" : "\(count) events"
  }

  private var medium: some View {
    let events = entry.selectedEvents
    return HStack(alignment: .top, spacing: 14) {
      VStack(alignment: .leading, spacing: 0) {
        Text(entry.selectedDate, format: .dateTime.weekday(.wide))
          .font(.caption)
          .foregroundStyle(.secondary)
        Text(entry.selectedDate, format: .dateTime.day())
          .font(.system(size: 34, weight: .semibold, design: .rounded))
        Spacer(minLength: 4)
        weekStrip
      }
      .frame(width: 126)

      VStack(alignment: .leading, spacing: 6) {
        Text(header)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
        ForEach(Array(events.prefix(2))) { event in
          eventRow(event)
        }
        Spacer(minLength: 0)
        if events.count > 2 {
          Text("+\(events.count - 2) more\(isToday ? " today" : "")")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var weekStrip: some View {
    HStack(spacing: 0) {
      ForEach(entry.weekDates, id: \.self) { day in
        let selected = calendar.isDate(day, inSameDayAs: entry.selectedDate)
        let hasEvents = entry.events.contains { calendar.isDate($0.start, inSameDayAs: day) }
        Button(intent: SelectVivordoCalendarDayIntent(dayKey: VivordoCalendarDates.dayKey(for: day))) {
          VStack(spacing: 2) {
            Text(day, format: .dateTime.weekday(.narrow))
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(.secondary)
            Text(day, format: .dateTime.day())
              .font(.system(size: 11, weight: selected ? .bold : .medium))
              .foregroundStyle(selected ? Color.white : Color.primary)
              .frame(width: 18, height: 18)
              .background {
                if selected {
                  Circle().fill(VivordoWidgetPalette.purple).widgetAccentable()
                }
              }
            Circle()
              .fill(hasEvents ? VivordoWidgetPalette.purple : .clear)
              .frame(width: 4, height: 4)
          }
          .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func eventRow(_ event: VivordoCalendarEvent) -> some View {
    HStack(spacing: 8) {
      RoundedRectangle(cornerRadius: 1.5)
        .fill(vivordoEventColor(event.kind))
        .frame(width: 3)
        .widgetAccentable()
      VStack(alignment: .leading, spacing: 1) {
        Text(event.title)
          .font(.system(size: 13, weight: .semibold))
          .lineLimit(1)
        Text(event.isAllDay ? "All day" : "\(vivordoTime(event.start)) – \(vivordoTime(event.end))")
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .frame(height: 34)
  }
}

private struct CalendarAccessoryView: View {
  let entry: VivordoCalendarEntry

  var body: some View {
    let upcoming = entry.todayRemaining
    let active = upcoming.first { $0.start <= entry.date }
    let later = upcoming.filter { $0.start > entry.date }
    VStack(alignment: .leading, spacing: 1) {
      Label(entry.connected ? entry.availability : "Open Vivordo to sync", systemImage: "calendar")
        .font(.headline)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .widgetAccentable()
      if let active {
        Text("Now: \(active.title)")
          .lineLimit(1)
          .privacySensitive()
      }
      if let next = later.first {
        // When free, the header already has the start time, so show length.
        Text("Next: \(next.title) · \(active == nil ? vivordoDuration(next.end.timeIntervalSince(next.start)) : vivordoTime(next.start))")
          .lineLimit(1)
          .privacySensitive()
      }
      if active == nil, later.count > 1 {
        Text("Then \(vivordoTime(later[1].start)) \(later[1].title)")
          .lineLimit(1)
          .foregroundStyle(.secondary)
          .privacySensitive()
      }
    }
    .font(.caption)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct StressScoreWidget: Widget {
  let kind = "VivordoStressScore"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: VivordoWidgetProvider()) { entry in
      StressScoreWidgetView(entry: entry)
        .containerBackground(for: .widget) { VivordoWidgetBackground() }
    }
    .configurationDisplayName("Stress Score")
    .description("See your latest Vivordo stress score at a glance.")
    .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryInline])
    .contentMarginsDisabled()
  }
}

private struct CapacityWidget: Widget {
  // Kept from the Wellness widget it replaces, so widgets people already
  // placed switch to Capacity instead of disappearing.
  let kind = "VivordoWellnessScore"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: VivordoWidgetProvider()) { entry in
      CapacityWidgetView(entry: entry)
        .containerBackground(for: .widget) { VivordoWidgetBackground() }
    }
    .configurationDisplayName("Capacity")
    .description("How much of today's Capacity is left, and what's left by tonight.")
    .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    .contentMarginsDisabled()
  }
}

private struct FitnessRingWidget: Widget {
  let kind = "VivordoFitnessRings"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: VivordoWidgetProvider()) { entry in
      FitnessRingWidgetView(entry: entry)
        .containerBackground(for: .widget) { VivordoWidgetBackground() }
    }
    .configurationDisplayName("Today’s Activity")
    .description("Track steps, active calories, and exercise progress.")
    .supportedFamilies([.systemSmall])
    .contentMarginsDisabled()
  }
}

private struct CalendarWidget: Widget {
  let kind = "VivordoCalendar"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: VivordoCalendarProvider()) { entry in
      CalendarWidgetView(entry: entry)
        .containerBackground(for: .widget) { VivordoWidgetBackground() }
    }
    .configurationDisplayName("Weekly Calendar")
    .description("See when you’re free next and switch days without opening Vivordo.")
    .supportedFamilies([.systemMedium, .accessoryRectangular])
    .contentMarginsDisabled()
  }
}

// A separate iOS 27 family leaves the existing small and medium widgets intact.
@available(iOS 27.0, *)
private struct DayDashboardWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "VivordoDayDashboard", provider: DayDashboardProvider()) { entry in
      DayDashboardView(entry: entry)
        .containerBackground(for: .widget) { VivordoWidgetBackground() }
        .widgetURL(URL(string: "com.vivordo.health://widget/myday"))
        .privacySensitive()
    }
    .configurationDisplayName("My Day Overview")
    .description("Your stress, schedule, activity and priorities, with quick access to mood and workouts.")
    .supportedFamilies([.systemExtraLargePortrait])
    .contentMarginsDisabled()
  }
}

private struct DashboardPriority: Identifiable {
  let id: Int
  let title: String
  let time: String
  let completed: Bool
  let start: Date?
  let source: String
  let isAllDay: Bool
}

private struct DayDashboardEntry: TimelineEntry {
  let date: Date
  let metrics: VivordoWidgetEntry
  let name: String
  let calendarConnected: Bool
  let events: [VivordoCalendarEvent]
  let priorities: [DashboardPriority]

  static func current(date: Date = .now) -> Self {
    let defaults = VivordoWidgetData.defaults
    let day = VivordoCalendarDates.dayKey(for: date)
    let calendarUpdated = Date(timeIntervalSince1970: defaults.double(forKey: "calendarWeekUpdatedAt") / 1000)
    let raw = defaults.string(forKey: "dashboardPrioritiesDay") == day
      ? (defaults.array(forKey: "dashboardPriorities") as? [[String: Any]] ?? []) : []
    return Self(date: date, metrics: .current(date: date),
                name: defaults.string(forKey: "dashboardName") ?? "",
                calendarConnected: defaults.bool(forKey: "dashboardCalendarConnected") &&
                  Calendar.current.isDate(calendarUpdated, inSameDayAs: date),
                events: VivordoCalendarEvent.current(key: "dashboardEvents"),
                priorities: raw.enumerated().map { index, value in
                  DashboardPriority(id: index, title: value["title"] as? String ?? "Priority",
                                    time: value["time"] as? String ?? "Anytime",
                                    completed: value["completed"] as? Bool ?? false,
                                    start: (value["startAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) },
                                    source: value["source"] as? String ?? "manual",
                                    isAllDay: value["isAllDay"] as? Bool ?? false)
                })
  }

  var timedEvents: [VivordoCalendarEvent] {
    let start = Calendar.current.startOfDay(for: date)
    let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
    return events.filter { !$0.isAllDay && $0.start < end && $0.end > start }
  }

  /// Today's timed events that have not ended yet.
  var remainingToday: [VivordoCalendarEvent] {
    calendarConnected ? timedEvents.filter { $0.end > date } : []
  }

  var activeEvent: VivordoCalendarEvent? { remainingToday.first { $0.start <= date } }
  var nextToday: VivordoCalendarEvent? { remainingToday.first { $0.start > date } }
  var eventsDoneToday: Int { calendarConnected ? timedEvents.filter { $0.end <= date }.count : 0 }
  var prioritiesDone: Int { priorities.filter(\.completed).count }

  /// Tomorrow's events, or nil without a calendar. The app always publishes
  /// through tomorrow (on Sunday it adds next Monday).
  var tomorrowEvents: [VivordoCalendarEvent]? {
    guard calendarConnected else { return nil }
    let calendar = Calendar.current
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))!
    return events.filter { calendar.isDate($0.start, inSameDayAs: tomorrow) }
  }

  var freeText: String {
    Calendar.current.component(.hour, from: date) >= 17 ? "Your evening is clear." : "The rest of your day is clear."
  }

  var summary: String {
    guard calendarConnected else { return "Your day, at a glance." }
    if let active = activeEvent { return "In \(active.title) until \(vivordoTime(active.end))." }
    if let next = nextToday { return "Free until \(vivordoTime(next.start)), then \(next.title)." }
    if let first = tomorrowEvents?.first(where: { !$0.isAllDay }) {
      return "\(freeText) \(first.title) at \(vivordoTime(first.start)) tomorrow."
    }
    return freeText
  }
}

private struct DayDashboardProvider: TimelineProvider {
  func placeholder(in context: Context) -> DayDashboardEntry { .current() }
  func getSnapshot(in context: Context, completion: @escaping (DayDashboardEntry) -> Void) {
    completion(.current())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<DayDashboardEntry>) -> Void) {
    let now = Date.now
    // Time-driven entries let Now & Next advance even when Flutter is asleep.
    let events = VivordoCalendarEvent.current(key: "dashboardEvents")
    let horizon = now.addingTimeInterval(3600)
    var dates = [now, Calendar.current.date(byAdding: .day, value: 1,
                        to: Calendar.current.startOfDay(for: now))!]
    dates += (1...4).map { now.addingTimeInterval(Double($0) * 900) }
    dates += events.flatMap { [$0.start, $0.end] }.filter { $0 > now && $0 < horizon }
    completion(Timeline(entries: Array(Set(dates)).sorted().map { .current(date: $0) },
                        policy: .after(horizon)))
  }
}

private func vivordoPill(_ state: (label: String, color: Color)) -> some View {
  Text(state.label)
    .font(.caption.weight(.semibold))
    .lineLimit(1)
    .padding(.horizontal, 10)
    .padding(.vertical, 3)
    .background(state.color.opacity(0.22), in: Capsule())
}

private struct DayDashboardView: View {
  let entry: DayDashboardEntry
  private var metrics: VivordoWidgetEntry { entry.metrics }
  private let accent = VivordoWidgetPalette.accent

  private var greeting: String {
    // Same cut-offs as the Home greeting in the app.
    let hour = Calendar.current.component(.hour, from: entry.date)
    let time = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
    return entry.name.isEmpty ? time : "\(time), \(entry.name)"
  }

  private func destination(_ name: String) -> URL {
    URL(string: "com.vivordo.health://widget/\(name)")!
  }

  private func tile<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
      // Link tints its label; an explicit colour keeps tile text neutral.
      .foregroundStyle(Color.primary)
  }

  private func heading(_ title: String) -> some View {
    Text(title).font(.caption).foregroundStyle(.secondary)
  }

  var body: some View {
    GeometryReader { geometry in
      // Laid out at the widget's real shape, shrunk only on phones narrower
      // than 360 pt. The widget's shape and the text size vary by phone, so
      // the first layout whose height fits is used; the shortcuts are never
      // pushed below the edge. No scrolling inside WidgetKit.
      let scale = min(1, geometry.size.width / 360)
      ViewThatFits(in: .vertical) {
        layout(activity: .bars, priorities: 3)
        layout(activity: .row, priorities: 2)
        layout(activity: .row, priorities: 1)
        layout(activity: .hidden, priorities: 1)
      }
      .padding(18)
      .frame(width: geometry.size.width / scale, height: geometry.size.height / scale,
             alignment: .top)
      .scaleEffect(scale)
      .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
    }
  }

  /// Activity as three bars, the three totals on one row, or left out.
  private enum ActivityStyle { case bars, row, hidden }

  private func layout(activity style: ActivityStyle, priorities: Int) -> some View {
    VStack(alignment: .leading, spacing: style == .bars ? 12 : 10) {
      HStack(spacing: 6) {
        VivordoMark()
          .fill(accent)
          .frame(width: 25, height: 20)
          .widgetAccentable()
          .accessibilityHidden(true)
        Text(entry.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(greeting)
          .font(.system(size: 24, weight: .bold))
          .lineLimit(1)
          .minimumScaleFactor(0.65)
        Text(entry.summary)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(style == .bars ? 2 : 1)
      }
      HStack(spacing: 10) {
        Link(destination: destination("home")) { tile { stressTile.frame(maxHeight: .infinity, alignment: .top) } }
        Link(destination: destination("myday")) { tile { prioritiesTile.frame(maxHeight: .infinity, alignment: .top) } }
      }
      .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 6) {
        heading("Now and next")
        Link(destination: destination("calendar")) { tile { nowAndNext } }
      }
      if style != .hidden {
        VStack(alignment: .leading, spacing: 6) {
          heading("Activity")
          Link(destination: destination("fitness")) {
            tile { if style == .bars { activity } else { activityRow } }
          }
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          heading("Priorities")
          Spacer()
          Link("Open My Day ›", destination: destination("myday"))
            .font(.caption)
            .foregroundStyle(accent)
        }
        Link(destination: destination("myday")) {
          tile { priorityList(limit: priorities) }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      HStack(spacing: 10) {
        shortcut("Mood check-in", icon: "heart.fill", color: .pink, route: "mood")
        shortcut("Start workout", icon: "dumbbell.fill", color: accent, route: "workout")
      }
    }
  }

  private var stressTile: some View {
    VStack(alignment: .leading, spacing: 6) {
      heading("Stress")
      HStack(spacing: 10) {
        Text(metrics.hasStress ? "\(metrics.stress)" : "—")
          .font(.system(size: 34, weight: .semibold, design: .rounded))
          .foregroundStyle(metrics.hasStress ? .primary : .tertiary)
        if let state = metrics.stressState {
          FitnessArc(progress: Double(metrics.stress) / 100, color: state.color, lineWidth: 5)
            .frame(width: 32, height: 32)
        }
      }
      if let state = metrics.stressState {
        vivordoPill(state)
      } else {
        Text("No reading today").font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private var prioritiesTile: some View {
    let total = entry.priorities.count
    let done = entry.prioritiesDone
    return VStack(alignment: .leading, spacing: 6) {
      heading("Priorities")
      HStack(spacing: 10) {
        if total > 0 {
          (Text("\(done)").font(.system(size: 34, weight: .semibold, design: .rounded))
            + Text("/\(total)").font(.system(size: 18, weight: .semibold, design: .rounded))
              .foregroundStyle(.secondary))
          FitnessArc(progress: Double(done) / Double(total), color: accent, lineWidth: 5)
            .frame(width: 32, height: 32)
        } else {
          Text("—")
            .font(.system(size: 34, weight: .semibold, design: .rounded))
            .foregroundStyle(.tertiary)
        }
      }
      Text(total == 0 ? "None set today" : done == total ? "All done" : "\(total - done) left today")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private var nowAndNext: some View {
    let active = entry.activeEvent
    let upcoming: (event: VivordoCalendarEvent, when: String)? = entry.nextToday.map { ($0, vivordoTime($0.start)) }
      ?? entry.tomorrowEvents?.first.map { ($0, $0.isAllDay ? "Tomorrow" : "Tomorrow \(vivordoTime($0.start))") }
    return VStack(alignment: .leading, spacing: 8) {
      if !entry.calendarConnected {
        Text("Open Vivordo for your schedule").font(.subheadline.weight(.semibold))
      } else {
        HStack(spacing: 8) {
          Circle()
            .fill(active == nil ? VivordoWidgetPalette.mint : accent)
            .frame(width: 8, height: 8)
          Text(active.map { "\($0.title) until \(vivordoTime($0.end))" }
            ?? entry.nextToday.map { "Free until \(vivordoTime($0.start))" }
            ?? "Free rest of today")
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
        }
        if let upcoming {
          HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
              .fill(vivordoEventColor(upcoming.event.kind))
              .frame(width: 3, height: 16)
              .padding(.horizontal, 2.5)
              .widgetAccentable()
            Text(upcoming.event.title).font(.subheadline).lineLimit(1)
            Spacer(minLength: 4)
            Text(upcoming.when).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
      }
    }
  }

  private var activity: some View {
    VStack(spacing: 10) {
      activityRow(value: metrics.steps, goal: metrics.stepsGoal, unit: "steps", color: accent)
      activityRow(value: metrics.calories, goal: metrics.caloriesGoal, unit: "cal", color: VivordoWidgetPalette.coral)
      activityRow(value: metrics.exerciseMinutes, goal: metrics.exerciseGoal, unit: "min", color: VivordoWidgetPalette.mint)
    }
  }

  /// The three totals side by side, for the compact layout.
  private var activityRow: some View {
    HStack(spacing: 12) {
      activityColumn(value: metrics.steps, goal: metrics.stepsGoal, unit: "steps", color: accent)
      activityColumn(value: metrics.calories, goal: metrics.caloriesGoal, unit: "cal", color: VivordoWidgetPalette.coral)
      activityColumn(value: metrics.exerciseMinutes, goal: metrics.exerciseGoal, unit: "min", color: VivordoWidgetPalette.mint)
    }
  }

  private func activityColumn(value: Int, goal: Int, unit: String, color: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      (Text(metrics.hasMetrics ? value.formatted() : "—").font(.subheadline.weight(.semibold))
        + Text(" \(unit)").font(.caption).foregroundStyle(.secondary))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      ProgressBar(progress: metrics.hasMetrics ? Double(value) / Double(goal) : 0, color: color)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func activityRow(value: Int, goal: Int, unit: String, color: Color) -> some View {
    VStack(spacing: 4) {
      HStack {
        (Text(metrics.hasMetrics ? value.formatted() : "—").font(.subheadline.weight(.semibold))
          + Text(" \(unit)").font(.caption).foregroundStyle(.secondary))
        Spacer()
        if metrics.hasMetrics && value >= goal {
          Label("Goal met", systemImage: "checkmark")
            .font(.caption)
            .foregroundStyle(.green)
        } else {
          Text("of \(goal.formatted())").font(.caption).foregroundStyle(.secondary)
        }
      }
      ProgressBar(progress: metrics.hasMetrics ? Double(value) / Double(goal) : 0, color: color)
    }
  }

  private func priorityList(limit: Int) -> some View {
    let ordered = entry.priorities.filter { !$0.completed } + entry.priorities.filter(\.completed)
    return VStack(alignment: .leading, spacing: 9) {
      if ordered.isEmpty {
        Text("No priorities yet").font(.subheadline.weight(.semibold))
        Text("Add one in My Day.").font(.caption).foregroundStyle(.secondary)
      } else {
        ForEach(Array(ordered.prefix(limit))) { priority in
          HStack(spacing: 9) {
            Image(systemName: priority.completed ? "checkmark.circle.fill" : "circle")
              .foregroundStyle(accent)
              .widgetAccentable()
            Text(priority.title)
              .font(.subheadline)
              .strikethrough(priority.completed)
              .foregroundStyle(priority.completed ? .secondary : .primary)
              .lineLimit(1)
            Spacer(minLength: 4)
            if !priority.completed {
              Text(priority.time).font(.caption2).foregroundStyle(.secondary)
            }
          }
        }
        if ordered.count > limit {
          Text("+\(ordered.count - limit) more").font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func shortcut(_ title: String, icon: String, color: Color, route: String) -> some View {
    Link(destination: destination(route)) {
      HStack(spacing: 8) {
        Image(systemName: icon).foregroundStyle(color).widgetAccentable()
        Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 14)
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.15)))
      .foregroundStyle(Color.primary)
    }
  }
}

private struct TodayAgendaWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "VivordoTodayAgenda", provider: DayDashboardProvider()) { entry in
      TodayAgendaView(entry: entry)
        .containerBackground(for: .widget) { VivordoWidgetBackground() }
        .widgetURL(URL(string: "com.vivordo.health://widget/myday"))
        .privacySensitive()
    }
    .configurationDisplayName("Today: Events & Priorities")
    .description("Your remaining calendar events and unfinished priorities in one timeline.")
    .supportedFamilies([.systemMedium, .systemLarge])
    .contentMarginsDisabled()
  }
}

private struct TodayAgendaItem: Identifiable {
  let id: String
  let title: String
  let time: String
  let badge: String
  let start: Date?
  let isPriority: Bool
  let isActive: Bool
  let color: Color
}

private extension DayDashboardEntry {
  func agendaItem(for event: VivordoCalendarEvent, index: Int) -> TodayAgendaItem {
    let active = !event.isAllDay && event.start <= date && event.end > date
    return TodayAgendaItem(
      id: "event-\(index)-\(event.id)", title: event.title,
      time: event.isAllDay ? "All day" : vivordoTime(event.start),
      badge: event.isAllDay ? "Event"
        : active ? "until \(vivordoTime(event.end))"
        : vivordoDuration(event.end.timeIntervalSince(event.start)),
      start: event.isAllDay ? Calendar.current.startOfDay(for: event.start) : event.start,
      isPriority: false, isActive: active, color: vivordoEventColor(event.kind))
  }

  var agendaItems: [TodayAgendaItem] {
    let calendar = Calendar.current
    let dayStart = calendar.startOfDay(for: date)
    let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)!
    let todayEvents = calendarConnected ? events.filter {
      $0.start < dayEnd && $0.end > date
    } : []
    var items = todayEvents.enumerated().map { agendaItem(for: $1, index: $0) }
    for priority in priorities where !priority.completed {
      // Generated priorities mirror their source event. Keep the calendar row
      // rather than showing the same commitment twice.
      let mirrorsEvent = priority.source == "calendar" && todayEvents.contains {
        $0.title == priority.title && $0.start == priority.start
      }
      if mirrorsEvent { continue }
      items.append(TodayAgendaItem(id: "priority-\(priority.id)", title: priority.title,
                                   time: priority.time, badge: "Priority",
                                   start: priority.isAllDay ? nil : priority.start, isPriority: true,
                                   isActive: false, color: .secondary))
    }
    return items.sorted {
      let lhs = $0.start ?? .distantFuture
      let rhs = $1.start ?? .distantFuture
      if lhs != rhs { return lhs < rhs }
      if $0.isPriority != $1.isPriority { return !$0.isPriority }
      return $0.id < $1.id
    }
  }
}

private struct TodayAgendaView: View {
  @Environment(\.widgetFamily) private var family
  let entry: DayDashboardEntry

  var body: some View {
    TodayAgendaContent(entry: entry, large: family == .systemLarge)
  }
}

private struct TodayAgendaContent: View {
  let entry: DayDashboardEntry
  let large: Bool
  private let accent = VivordoWidgetPalette.accent

  private func destination(_ name: String) -> URL {
    URL(string: "com.vivordo.health://widget/\(name)")!
  }

  var body: some View {
    let items = entry.agendaItems
    let shown = Array(items.prefix(large ? 7 : 3))
    VStack(alignment: .leading, spacing: 0) {
      Link(destination: destination("myday")) {
        HStack(spacing: 6) {
          VivordoMark()
            .fill(accent)
            .frame(width: 20, height: 16)
            .widgetAccentable()
            .accessibilityHidden(true)
          Text("Today").font(.system(size: 16, weight: .semibold))
          Spacer(minLength: 4)
          Text("\(entry.date.formatted(.dateTime.weekday(.abbreviated).day()))\(items.isEmpty ? "" : " · \(items.count) left")")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .foregroundStyle(Color.primary)
      }
      if shown.isEmpty {
        caughtUp.padding(.top, 12)
      } else {
        VStack(spacing: 0) {
          ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
            Link(destination: destination(item.isPriority ? "myday" : "calendar")) { row(item).foregroundStyle(Color.primary) }
            if index < shown.count - 1, !item.isActive, !shown[index + 1].isActive {
              Divider()
            }
          }
        }
        .padding(.top, 6)
        Spacer(minLength: 0)
        if items.count > shown.count {
          Text("+\(items.count - shown.count) more today").font(.caption2).foregroundStyle(.secondary)
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func row(_ item: TodayAgendaItem) -> some View {
    HStack(spacing: 8) {
      Text(item.isActive ? "Now" : item.time)
        .font(.caption2.weight(item.isActive ? .semibold : .regular))
        .foregroundStyle(item.isActive ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary))
        .frame(width: 52, alignment: .leading)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      RoundedRectangle(cornerRadius: 1.5)
        .fill(item.color)
        .frame(width: 3, height: 24)
        .widgetAccentable()
      Text(item.title)
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 3) {
        if item.isPriority { Image(systemName: "circle").font(.system(size: 8, weight: .semibold)) }
        Text(item.badge)
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .overlay(Capsule().stroke(VivordoWidgetPalette.track))
    }
    .frame(height: 34)
    .padding(.horizontal, item.isActive ? 6 : 0)
    .background {
      if item.isActive { RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.12)) }
    }
    .padding(.horizontal, item.isActive ? -6 : 0)
  }

  private var doneSummary: String {
    var parts: [String] = []
    if entry.eventsDoneToday > 0 {
      parts.append("\(entry.eventsDoneToday) \(entry.eventsDoneToday == 1 ? "event" : "events") done")
    }
    if !entry.priorities.isEmpty {
      parts.append("\(entry.prioritiesDone) of \(entry.priorities.count) priorities")
    }
    return parts.isEmpty ? "Nothing left on today’s list" : parts.joined(separator: " · ")
  }

  @ViewBuilder private var caughtUp: some View {
    if !entry.calendarConnected && entry.priorities.isEmpty {
      Text("Your day at a glance").font(.subheadline.bold())
      Text("Open Vivordo to refresh your day.").font(.caption).foregroundStyle(.secondary)
      Spacer(minLength: 0)
    } else {
      HStack(spacing: 10) {
        Image(systemName: "checkmark")
          .font(.system(size: 15, weight: .bold))
          .foregroundStyle(.white)
          .frame(width: 32, height: 32)
          .background(VivordoWidgetPalette.mint, in: Circle())
          .widgetAccentable()
        VStack(alignment: .leading, spacing: 1) {
          Text("All caught up").font(.system(size: 15, weight: .semibold))
          Text(large ? entry.freeText : doneSummary)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      if large { largeCaughtUp } else { mediumTomorrow }
    }
  }

  @ViewBuilder private var mediumTomorrow: some View {
    Spacer(minLength: 0)
    if let first = entry.tomorrowEvents?.first {
      Divider().padding(.bottom, 6)
      HStack(spacing: 8) {
        Text("Tomorrow").font(.caption2).foregroundStyle(.secondary)
        RoundedRectangle(cornerRadius: 1.5).fill(vivordoEventColor(first.kind)).frame(width: 3, height: 16)
          .widgetAccentable()
        Text(first.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        Spacer(minLength: 4)
        Text(first.isAllDay ? "All day" : vivordoTime(first.start)).font(.caption2).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private var largeCaughtUp: some View {
    HStack(spacing: 16) {
      stat("\(entry.eventsDoneToday)", entry.eventsDoneToday == 1 ? "event" : "events")
      if !entry.priorities.isEmpty {
        stat("\(entry.prioritiesDone)/\(entry.priorities.count)", "priorities")
      }
      if entry.metrics.hasMetrics {
        stat("\(entry.metrics.exerciseMinutes)", "active min")
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    .overlay(alignment: .topLeading) {
      Text("Done today").font(.caption2).foregroundStyle(.secondary).padding([.leading, .top], 10)
    }
    .padding(.top, 14)
    if let tomorrow = entry.tomorrowEvents {
      let calendar = Calendar.current
      let tomorrowDate = calendar.date(byAdding: .day, value: 1, to: entry.date)!
      Text("Tomorrow · \(tomorrowDate.formatted(.dateTime.weekday(.abbreviated).day()))")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.top, 14)
      if tomorrow.isEmpty {
        Text("Nothing scheduled").font(.subheadline).padding(.top, 6)
      }
      VStack(spacing: 0) {
        ForEach(Array(tomorrow.prefix(3).enumerated()), id: \.element.id) { index, event in
          row(entry.agendaItem(for: event, index: index))
          if index < min(tomorrow.count, 3) - 1 { Divider() }
        }
      }
      Spacer(minLength: 0)
      if tomorrow.count > 3 {
        Text("+\(tomorrow.count - 3) more tomorrow").font(.caption2).foregroundStyle(.secondary)
      }
    } else {
      Spacer(minLength: 0)
    }
  }

  private func stat(_ value: String, _ label: String) -> some View {
    (Text(value).font(.subheadline.weight(.semibold)) + Text(" \(label)").font(.caption).foregroundStyle(.secondary))
      .padding(.top, 16)
  }
}

// MARK: - Mood

/// The five check-ins the Mood widget offers, on the app's mood scale
/// (MetricsService.moodScoreForLabel) with the colours of its check-in sheet.
private struct VivordoMood: Identifiable {
  let label: String
  let score: Int
  // -1 is a deep frown, 1 a broad smile.
  let smile: CGFloat
  let color: Color
  var id: Int { score }

  static let all: [VivordoMood] = [
    VivordoMood(label: "Awful", score: 10, smile: -1, color: Color(red: 0.94, green: 0.27, blue: 0.27)),
    VivordoMood(label: "Down", score: 30, smile: -0.5, color: Color(red: 0.48, green: 0.43, blue: 0.96)),
    VivordoMood(label: "Okay", score: 50, smile: 0, color: Color(red: 1.00, green: 0.58, blue: 0.00)),
    VivordoMood(label: "Good", score: 75, smile: 0.55, color: Color(red: 0.20, green: 0.78, blue: 0.35)),
    VivordoMood(label: "Great", score: 95, smile: 1, color: Color(red: 0.13, green: 0.77, blue: 0.37)),
  ]

  /// Any 0–100 score, including one from the in-app slider, on the app's
  /// label thresholds (MetricsService.moodLabelForScore).
  static func forScore(_ score: Int) -> VivordoMood {
    switch score {
    case 80...: return all[4]
    case 60..<80: return all[3]
    case 40..<60: return all[2]
    case 20..<40: return all[1]
    default: return all[0]
    }
  }
}

/// A drawn mood face. Emoji rendered as empty boxes in widgets on the
/// simulator, and a shape also reads in the Lock Screen's single colour.
private struct MoodFace: View {
  let smile: CGFloat
  var lineWidth: CGFloat = 2

  var body: some View {
    GeometryReader { proxy in
      let size = min(proxy.size.width, proxy.size.height)
      ZStack {
        Circle().strokeBorder(lineWidth: lineWidth)
        HStack(spacing: size * 0.22) {
          Circle().frame(width: size * 0.11, height: size * 0.11)
          Circle().frame(width: size * 0.11, height: size * 0.11)
        }
        .offset(y: -size * 0.12)
        if smile >= 1 {
          // Great: an open grin, so it reads apart from Good's smile.
          MoodMouth(smile: smile, open: true)
            .fill()
            .frame(width: size * 0.5, height: size * 0.22)
            .offset(y: size * 0.16)
        } else {
          MoodMouth(smile: smile)
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .frame(width: size * 0.46, height: size * 0.2)
            .offset(y: size * 0.18)
        }
      }
      .frame(width: size, height: size)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .accessibilityHidden(true)
  }
}

private struct MoodMouth: Shape {
  let smile: CGFloat
  var open = false

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let edge = open ? rect.minY : rect.midY - smile * rect.height / 2
    path.move(to: CGPoint(x: rect.minX, y: edge))
    path.addQuadCurve(
      to: CGPoint(x: rect.maxX, y: edge),
      control: CGPoint(x: rect.midX, y: open ? rect.maxY * 1.6 : rect.midY + smile * rect.height)
    )
    if open { path.closeSubpath() }
    return path
  }
}

/// Logs a check-in from the Mood widget without opening the app. Each tap is
/// queued under its own key; the app saves it with its tap time on its next
/// launch or return to the foreground (HomeWidgetService.syncMoodWidget).
struct LogMoodIntent: AppIntent {
  static var title: LocalizedStringResource = "Log mood"
  static var description = IntentDescription("Logs a Vivordo mood check-in.")
  static var openAppWhenRun = false
  static var isDiscoverable = false

  @Parameter(title: "Score")
  var score: Int

  init() {}

  init(score: Int) {
    self.score = score
  }

  func perform() async throws -> some IntentResult {
    let defaults = VivordoWidgetData.defaults
    // Taps only count for a signed-in account, so another person's check-in
    // never lands in the next account to sign in.
    guard let account = defaults.string(forKey: "moodAccount"), !account.isEmpty else {
      return .result()
    }
    let mood = VivordoMood.forScore(score)
    let now = Date()
    defaults.set([
      "score": mood.score,
      "label": mood.label,
      "at": now.timeIntervalSince1970 * 1_000,
      "account": account,
    ], forKey: "\(VivordoMoodEntry.queuePrefix)\(UUID().uuidString)")
    defaults.set(mood.score, forKey: "moodTapScore")
    defaults.set(now.timeIntervalSince1970, forKey: "moodTapAt")
    WidgetCenter.shared.reloadTimelines(ofKind: "VivordoMood")
    return .result()
  }
}

private struct VivordoMoodEntry: TimelineEntry {
  static let queuePrefix = "pendingMood."
  // How long the "logged" confirmation shows before the widget asks again.
  static let confirmationLifetime: TimeInterval = 5 * 60

  let date: Date
  let signedIn: Bool
  // Today's check-ins: saved ones plus taps still waiting for the app.
  let todayCount: Int
  let last: (mood: VivordoMood, at: Date)?
  // The latest widget tap, while its confirmation shows.
  let confirmed: (mood: VivordoMood, at: Date)?
  let confirmationEnds: Date?

  static func current(date: Date = .now) -> VivordoMoodEntry {
    let defaults = VivordoWidgetData.defaults
    let account = defaults.string(forKey: "moodAccount") ?? ""
    let today = VivordoCalendarDates.dayKey(for: date)

    let queued: [(score: Int, at: Date)] = defaults.dictionaryRepresentation()
      .compactMap { key, value in
        guard key.hasPrefix(queuePrefix),
              let entry = value as? [String: Any],
              entry["account"] as? String == account,
              let score = entry["score"] as? Int,
              let at = entry["at"] as? Double else { return nil }
        return (score, Date(timeIntervalSince1970: at / 1_000))
      }
      .filter { VivordoCalendarDates.dayKey(for: $0.at) == today }

    let savedToday = defaults.string(forKey: "moodDay") == today
    var latest: (score: Int, at: Date)?
    let savedScore = VivordoWidgetData.integer("moodLastScore", fallback: -1)
    let savedAt = defaults.double(forKey: "moodLastAt")
    if savedToday, savedScore >= 0, savedAt > 0 {
      latest = (savedScore, Date(timeIntervalSince1970: savedAt / 1_000))
    }
    for tap in queued where latest.map({ tap.at > $0.at }) ?? true {
      latest = tap
    }

    let tapAt = defaults.double(forKey: "moodTapAt")
    let tapDate = Date(timeIntervalSince1970: tapAt)
    let ends = tapDate.addingTimeInterval(confirmationLifetime)
    let showing = !account.isEmpty && tapAt > 0 && date >= tapDate && date < ends

    return VivordoMoodEntry(
      date: date,
      signedIn: !account.isEmpty,
      todayCount: (savedToday ? VivordoWidgetData.integer("moodTodayCount", fallback: 0) : 0) + queued.count,
      last: latest.map { (VivordoMood.forScore($0.score), $0.at) },
      confirmed: showing
        ? (VivordoMood.forScore(VivordoWidgetData.integer("moodTapScore", fallback: 50)), tapDate)
        : nil,
      confirmationEnds: showing ? ends : nil
    )
  }
}

private struct VivordoMoodProvider: TimelineProvider {
  func placeholder(in context: Context) -> VivordoMoodEntry { .current() }

  func getSnapshot(in context: Context, completion: @escaping (VivordoMoodEntry) -> Void) {
    completion(.current())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<VivordoMoodEntry>) -> Void) {
    let now = Date()
    let entry = VivordoMoodEntry.current(date: now)
    var entries = [entry]
    // Ask again once the confirmation ends, and start a fresh count at midnight.
    if let ends = entry.confirmationEnds {
      entries.append(.current(date: ends))
    }
    if let midnight = Calendar.autoupdatingCurrent.date(
      byAdding: .day, value: 1, to: Calendar.autoupdatingCurrent.startOfDay(for: now)
    ) {
      entries.append(.current(date: midnight))
    }
    completion(Timeline(entries: entries.sorted { $0.date < $1.date }, policy: .after(now.addingTimeInterval(30 * 60))))
  }
}

private struct MoodWidget: Widget {
  let kind = "VivordoMood"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: VivordoMoodProvider()) { entry in
      MoodWidgetView(entry: entry)
        .containerBackground(for: .widget) { VivordoWidgetBackground() }
    }
    .configurationDisplayName("Mood")
    .description("Log how you're feeling without opening Vivordo.")
    .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    .contentMarginsDisabled()
  }
}

private struct MoodWidgetView: View {
  let entry: VivordoMoodEntry
  @Environment(\.widgetFamily) private var family

  private static let moodURL = URL(string: "com.vivordo.health://widget/mood")!

  var body: some View {
    if !entry.signedIn {
      signedOut
    } else {
      switch family {
      case .accessoryRectangular: lockScreen
      case .systemSmall: small
      default: medium
      }
    }
  }

  // MARK: Pieces

  private var countText: String? {
    entry.todayCount > 0 ? "\(entry.todayCount) today" : nil
  }

  /// "✓ Good logged · 2:14 PM" after a tap, otherwise the question.
  @ViewBuilder
  private func status(_ font: Font) -> some View {
    if let confirmed = entry.confirmed {
      Label {
        Text("\(confirmed.mood.label) logged · \(confirmed.at.formatted(date: .omitted, time: .shortened))")
      } icon: {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
      }
      .font(font.weight(.semibold))
      .lineLimit(1)
      .minimumScaleFactor(0.8)
    } else {
      Text("How are you feeling?")
        .font(font.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
  }

  private func face(_ mood: VivordoMood, size: CGFloat, faceSize: CGFloat, radius: CGFloat) -> some View {
    let hit = entry.confirmed?.mood.score == mood.score
    return Button(intent: LogMoodIntent(score: mood.score)) {
      MoodFace(smile: mood.smile, lineWidth: faceSize / 11)
        .foregroundStyle(hit ? Color.white : mood.color)
        .frame(width: faceSize, height: faceSize)
        .frame(width: size, height: size)
        .background(
          RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(hit ? mood.color : Color.primary.opacity(0.08))
        )
        .overlay(
          RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(hit ? Color.white : Color.clear, lineWidth: 2.5)
        )
        .overlay(alignment: .topTrailing) {
          if hit {
            Image(systemName: "checkmark.circle.fill")
              .font(.system(size: 15, weight: .bold))
              .symbolRenderingMode(.palette)
              .foregroundStyle(.white, .green)
              .offset(x: 5, y: -5)
          }
        }
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Log \(mood.label)")
  }

  private var header: some View {
    HStack(spacing: 6) {
      VivordoMark()
        .fill(VivordoWidgetPalette.accent)
        .frame(width: 18, height: 14)
        .widgetAccentable()
        .accessibilityHidden(true)
      status(.subheadline)
      Spacer(minLength: 4)
      if let countText {
        Text(countText).font(.caption).foregroundStyle(.secondary)
      } else if entry.confirmed == nil, let last = entry.last {
        Text("Last: \(last.mood.label)").font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  // MARK: Families

  private var medium: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Spacer(minLength: 8)
      HStack(spacing: 0) {
        ForEach(VivordoMood.all) { mood in
          VStack(spacing: 5) {
            face(mood, size: 50, faceSize: 28, radius: 15)
            Text(mood.label)
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity)
        }
      }
    }
    .padding(16)
    .widgetURL(Self.moodURL)
  }

  private var small: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        VivordoMark()
          .fill(VivordoWidgetPalette.accent)
          .frame(width: 16, height: 13)
          .widgetAccentable()
          .accessibilityHidden(true)
        Text("Mood").font(.footnote.weight(.semibold))
        Spacer(minLength: 2)
        if let countText {
          Text(countText).font(.caption2).foregroundStyle(.secondary)
        }
      }
      status(.caption)
        .padding(.top, 6)
      Spacer(minLength: 6)
      // Three faces, then two centred with the same gap. The full check-in
      // is a tap anywhere else on the widget (widgetURL).
      GeometryReader { geometry in
        let gap = max(6, (geometry.size.width - 3 * 38) / 2)
        VStack(spacing: 6) {
          HStack(spacing: gap) {
            ForEach(VivordoMood.all.prefix(3)) { mood in
              face(mood, size: 38, faceSize: 22, radius: 11)
            }
          }
          HStack(spacing: gap) {
            ForEach(VivordoMood.all.suffix(2)) { mood in
              face(mood, size: 38, faceSize: 22, radius: 11)
            }
          }
        }
        .frame(maxWidth: .infinity)
      }
      .frame(height: 82)
    }
    .padding(14)
    .widgetURL(Self.moodURL)
  }

  private var lockScreen: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        status(.caption2)
        Spacer(minLength: 2)
        if let countText {
          Text(countText).font(.caption2).foregroundStyle(.secondary)
        }
      }
      HStack(spacing: 4) {
        ForEach(VivordoMood.all) { mood in
          let hit = entry.confirmed?.mood.score == mood.score
          Button(intent: LogMoodIntent(score: mood.score)) {
            MoodFace(smile: mood.smile, lineWidth: 1.5)
              .frame(width: 16, height: 16)
              .frame(maxWidth: .infinity, minHeight: 26)
              .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                  .fill(Color.primary.opacity(hit ? 0.55 : 0.15))
              )
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Log \(mood.label)")
        }
      }
    }
    .widgetURL(Self.moodURL)
  }

  private var signedOut: some View {
    VStack(spacing: 6) {
      Image(systemName: "face.smiling")
        .font(.title2)
        .foregroundStyle(VivordoWidgetPalette.accent)
      Text("Sign in to Vivordo to log your mood")
        .font(.caption.weight(.semibold))
        .multilineTextAlignment(.center)
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .widgetURL(URL(string: "com.vivordo.health://widget/home"))
  }
}

// MARK: - Capacity Live Activity

/// My Day's Capacity left on the Lock Screen and in the Dynamic Island, over
/// today's timed plan coloured by how draining each stretch is. The app
/// starts and updates it (CapacityLiveActivityManager in AppDelegate.swift);
/// between updates iOS moves the elapsed fill and the countdown itself.
private struct CapacityLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: CapacityActivityAttributes.self) { context in
      CapacityActivityCard(state: context.state)
        .padding(16)
        .activityBackgroundTint(Color(red: 0.055, green: 0.050, blue: 0.085))
        .activitySystemActionForegroundColor(.white)
        .widgetURL(CapacityActivityStyle.url)
    } dynamicIsland: { context in
      let state = context.state
      let next = state.upNext(at: Date())
      return DynamicIsland {
        // The ring and its label share one row, so they line up: in the
        // leading region the ring sat beside the camera, a line above the
        // label, and the label is too wide to join it there.
        DynamicIslandExpandedRegion(.center) {
          HStack(spacing: 12) {
            CapacityActivityRing(state: state, size: 44, lineWidth: 5)
            VStack(alignment: .leading, spacing: 1) {
              Text("Capacity left").font(.subheadline.weight(.semibold))
              CapacityActivityTonight(state: state)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 4)
        }
        // What's next sits in a full-width row: the trailing region beside
        // the camera is too narrow for "in 25 minutes".
        DynamicIslandExpandedRegion(.bottom) {
          VStack(spacing: 8) {
            CapacityActivityNext(block: next, row: true)
            // No bar for a day with nothing on it.
            if !state.blocks.isEmpty {
              CapacityActivityTimeline(state: state, hours: false)
            }
          }
          .padding(.horizontal, 4)
        }
      } compactLeading: {
        HStack(spacing: 5) {
          CapacityActivityRing(state: state, size: 18, lineWidth: 3, number: false)
          Text("\(state.left)")
            .font(.caption.weight(.semibold))
            .foregroundStyle(CapacityActivityStyle.capacity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Capacity \(state.left) left")
      } compactTrailing: {
        // Up next: a dot in its colour, then a timer iOS ticks to its start
        // (the start time when that's over an hour off), "Now" while it's
        // on, "Clear" when nothing else is booked.
        let now = Date()
        let color = next.map { CapacityActivityStyle.color($0.level) } ?? VivordoWidgetPalette.mint
        HStack(spacing: 5) {
          Circle().fill(color).frame(width: 7, height: 7)
          Group {
            if let next, next.start > now {
              if next.start.timeIntervalSince(now) > 3_600 {
                Text(next.start, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
              } else {
                // A timer text takes all the width it's offered, so it gets
                // just enough for "9:59" or "59:59" to sit next to the dot.
                Text(timerInterval: now...next.start, countsDown: true)
                  .monospacedDigit()
                  .multilineTextAlignment(.trailing)
                  .frame(maxWidth: next.start.timeIntervalSince(now) < 600 ? 30 : 40)
              }
            } else {
              Text(next == nil ? "Clear" : "Now")
            }
          }
          .font(.caption.weight(.semibold))
          .foregroundStyle(color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          next.map {
            $0.start <= now
              ? "Now: \($0.title)"
              : "Next: \($0.title) at \($0.start.formatted(date: .omitted, time: .shortened))"
          } ?? "Nothing else booked"
        )
      } minimal: {
        // All iOS shows while another app's activity shares the island: the
        // ring, with the number inside it.
        ZStack {
          CapacityActivityRing(state: state, size: 21, lineWidth: 2.5, number: false)
          Text("\(state.left)")
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .frame(width: 15)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Capacity \(state.left) left")
      }
      .widgetURL(CapacityActivityStyle.url)
      .keylineTint(CapacityActivityStyle.capacity)
    }
  }
}

private enum CapacityActivityStyle {
  static let url = URL(string: "com.vivordo.health://widget/myday")
  static let capacity = VivordoWidgetPalette.darkModePurple
  static let secondary = Color(white: 0.71)

  /// The app's Demand blue for moderate, a quieter one for light, amber
  /// for heavy and mint for rest. Always on a dark card.
  static func color(_ level: String) -> Color {
    switch level {
    case "rest": return VivordoWidgetPalette.mint
    case "light": return Color(red: 0.36, green: 0.44, blue: 0.66)
    case "heavy": return Color(red: 1.00, green: 0.71, blue: 0.28)
    default: return Color(red: 0.50, green: 0.65, blue: 1.00)
    }
  }

  static func tonight(_ state: CapacityActivityAttributes.ContentState) -> String {
    state.byTonight < 0 ? "Short by \(-state.byTonight) tonight" : "\(state.byTonight) by tonight"
  }
}

private struct CapacityActivityRing: View {
  let state: CapacityActivityAttributes.ContentState
  let size: CGFloat
  let lineWidth: CGFloat
  var number = true

  var body: some View {
    ZStack {
      Circle().stroke(CapacityActivityStyle.capacity.opacity(0.25), lineWidth: lineWidth)
      Circle()
        .trim(from: 0, to: min(1, max(0, Double(state.left) / Double(max(state.morning, 1)))))
        .stroke(CapacityActivityStyle.capacity, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        .rotationEffect(.degrees(-90))
      if number {
        Text("\(state.left)")
          .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
          .foregroundStyle(.white)
          .minimumScaleFactor(0.6)
      }
    }
    .frame(width: size, height: size)
    .padding(lineWidth / 2)
    .accessibilityHidden(true)
  }
}

private struct CapacityActivityTonight: View {
  let state: CapacityActivityAttributes.ContentState

  var body: some View {
    Text(CapacityActivityStyle.tonight(state))
      .font(.caption)
      .foregroundStyle(state.byTonight < 0 ? CapacityActivityStyle.color("heavy") : CapacityActivityStyle.secondary)
      .lineLimit(1)
  }
}

/// What's on, or what's next and how soon, in that block's colour.
private struct CapacityActivityNext: View {
  let block: CapacityActivityAttributes.Block?
  /// One line across the full width (title, then when), for the Dynamic
  /// Island; else stacked on the trailing side of the Lock Screen card.
  var row = false

  var body: some View {
    let time = (block.map(when) ?? Text("Clear"))
      .font((row ? Font.subheadline : .headline).weight(.semibold))
      .foregroundStyle(block.map { CapacityActivityStyle.color($0.level) } ?? VivordoWidgetPalette.mint)
      .multilineTextAlignment(.trailing)
    let title = Text(block?.title ?? "Nothing else booked")
      .font(row ? .subheadline : .caption)
      .foregroundStyle(CapacityActivityStyle.secondary)
    Group {
      if row {
        HStack(spacing: 8) {
          title
          Spacer(minLength: 8)
          time.layoutPriority(1)
        }
      } else {
        VStack(alignment: .trailing, spacing: 1) {
          time
          title
        }
        .frame(maxWidth: 132, alignment: .trailing)
      }
    }
    .lineLimit(1)
  }

  /// "Now" while it's on, a countdown iOS keeps ticking inside the hour
  /// before, and the start time further out.
  private func when(_ block: CapacityActivityAttributes.Block) -> Text {
    let now = Date()
    if block.start <= now { return Text("Now") }
    if block.start.timeIntervalSince(now) > 3_600 { return Text(block.start, style: .time) }
    return Text(
      .currentDate,
      format: .reference(
        to: block.start,
        allowedFields: [.minute],
        maxFieldCount: 1,
        thresholdField: .minute
      )
    )
  }
}

/// Today's plan as blocks on a bar, everything one thickness. The lighter
/// fill is the day so far: a timer progress bar, so iOS keeps its edge at
/// now without the app.
private struct CapacityActivityTimeline: View {
  let state: CapacityActivityAttributes.ContentState
  var hours = true

  private static let thickness: CGFloat = 12

  var body: some View {
    let now = Date()
    let span = state.span(on: now)
    let length = span.upperBound.timeIntervalSince(span.lowerBound)
    let at = { (date: Date) in
      min(1, max(0, date.timeIntervalSince(span.lowerBound) / length))
    }
    VStack(spacing: 5) {
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          ProgressView(timerInterval: span, countsDown: false) {
            EmptyView()
          } currentValueLabel: {
            EmptyView()
          }
          .progressViewStyle(.linear)
          .tint(.white.opacity(0.28))
          .scaleEffect(x: 1, y: Self.thickness / 4, anchor: .center)
          ForEach(state.blocks, id: \.self) { block in
            let x = at(block.start) * geo.size.width
            Capsule()
              .fill(CapacityActivityStyle.color(block.level))
              .opacity(block.end <= now ? 0.4 : 1)
              .frame(width: max(5, at(block.end) * geo.size.width - x), height: Self.thickness)
              .offset(x: x)
          }
        }
        .frame(height: Self.thickness)
        .clipShape(Capsule())
      }
      .frame(height: Self.thickness)
      if hours {
        GeometryReader { geo in
          let count = Int(length / 3_600)
          let step = max(1, Int((Double(count) / 5).rounded(.up)))
          ForEach(Array(stride(from: 0, through: count, by: step)), id: \.self) { offset in
            let date = span.lowerBound.addingTimeInterval(Double(offset) * 3_600)
            Text(date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)))
              .font(.system(size: 11))
              .foregroundStyle(Color(white: 0.56))
              .fixedSize()
              .position(
                x: min(geo.size.width - 6, max(6, Double(offset) / Double(max(count, 1)) * geo.size.width)),
                y: 7
              )
          }
        }
        .frame(height: 14)
      }
    }
    .accessibilityHidden(true)
  }
}

private struct CapacityActivityCard: View {
  let state: CapacityActivityAttributes.ContentState

  var body: some View {
    let next = state.upNext(at: Date())
    VStack(spacing: 12) {
      HStack(spacing: 12) {
        CapacityActivityRing(state: state, size: 50, lineWidth: 6)
        VStack(alignment: .leading, spacing: 2) {
          Text("Capacity left")
            .font(.headline)
            .foregroundStyle(.white)
          // One line where it fits beside what's next, else two.
          ViewThatFits(in: .horizontal) {
            Text("\(state.morning) this morning · \(CapacityActivityStyle.tonight(state))")
            Text("\(state.morning) this morning\n\(CapacityActivityStyle.tonight(state))")
          }
          .font(.caption)
          .foregroundStyle(state.byTonight < 0 ? CapacityActivityStyle.color("heavy") : CapacityActivityStyle.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        CapacityActivityNext(block: next)
      }
      CapacityActivityTimeline(state: state)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label(next))
  }

  private func label(_ next: CapacityActivityAttributes.Block?) -> String {
    let base = "Capacity \(state.left) left, started at \(state.morning), \(CapacityActivityStyle.tonight(state))."
    guard let next else { return base + " Nothing else booked." }
    let time = next.start.formatted(date: .omitted, time: .shortened)
    return base + (next.start <= Date() ? " Now: \(next.title)." : " Next: \(next.title) at \(time).")
  }
}
