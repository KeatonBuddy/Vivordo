import SwiftUI
import WatchKit

/// The app in three crown pages: what's left of today's Capacity, the rest
/// of today with what each thing takes, and the three things to do here.
struct TodayView: View {
  @EnvironmentObject private var store: WatchSnapshotStore
  @EnvironmentObject private var resets: ResetScheduler
  @Environment(\.scenePhase) private var scenePhase
  // Here, not on the pages: a pushed screen pops by its binding (dismiss()
  // drops to the watch's app view on some models).
  @State private var showMood = false
  @State private var showWorkouts = false

  var body: some View {
    Group {
      if let snapshot = store.snapshot {
        TabView {
          NowPage(snapshot: snapshot)
          DayPage(snapshot: snapshot)
          DoPage(snapshot: snapshot, showMood: $showMood, showWorkouts: $showWorkouts)
        }
        .tabViewStyle(.verticalPage)
      } else {
        ScrollView { empty }
          .navigationTitle("Today")
      }
    }
    .navigationDestination(isPresented: $showMood) {
      MoodView { showMood = false }
    }
    .navigationDestination(isPresented: $showWorkouts) {
      WorkoutStartView { showWorkouts = false }
    }
    .onChange(of: scenePhase) { _, phase in
      guard phase == .active else { return }
      store.refresh()
      resets.openIfAsked()
    }
  }

  private var empty: some View {
    VStack(spacing: 8) {
      Text("Nothing here yet")
        .font(.headline)
      Text("Open Vivordo on your iPhone once and today's Capacity will follow you here.")
        .font(.footnote)
        .foregroundStyle(WatchPalette.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(.top, 24)
    .scenePadding(.horizontal)
  }
}

// MARK: Now

/// One glance: what's left, what's left by tonight, what's next and what it
/// takes. When the plan takes more than is left, the priority to move.
private struct NowPage: View {
  let snapshot: WatchSnapshot
  /// The fix just sent to the phone, until its next snapshot drops it.
  @State private var moved: String?

  var body: some View {
    let s = snapshot
    ScrollView {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          // By screen width (47 on a 40 mm watch, 60 on a 46 mm one), so the page
          // fits without scrolling and the crown turns straight to the next.
          ScoreRing(value: s.capacityLeft ?? s.capacityScore, color: WatchPalette.capacity)
            .frame(width: ringSize, height: ringSize)
          VStack(alignment: .leading, spacing: 1) {
            Text("Capacity").font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            Text(leftLine(s))
              .font(.footnote)
              .foregroundStyle(WatchPalette.secondary)
              .lineLimit(1).minimumScaleFactor(0.7)
            if let tonight = s.capacityByTonight, s.capacityLeft != nil {
              Text(tonight < 0 ? "Short by \(-tonight)" : "\(tonight) by tonight")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tonight < 0 ? WatchPalette.short : WatchPalette.demand)
                .lineLimit(1).minimumScaleFactor(0.7)
            }
          }
          Spacer(minLength: 0)
        }

        let fix = (s.capacityByTonight ?? 0) < 0 ? s.fix : nil
        if let fix {
          fixCard(fix)
        } else if let next = nextItem(s) {
          nextCard(next.title, at: next.start, cost: next.cost)
        }

        // A fix on offer fills the screen with its button; the bar is back
        // once it's taken.
        if fix == nil || moved == fix?.priorityId,
           let spent = s.capacitySpent, let booked = s.capacityBooked, let free = s.capacityByTonight {
          VStack(alignment: .leading, spacing: 3) {
            DayStrip(spent: spent, booked: booked, free: free)
            (Text("\(spent) spent · \(booked) booked · ")
              + Text(free < 0 ? "\(-free) over" : "\(free) free")
                .foregroundStyle(free < 0 ? WatchPalette.short : WatchPalette.secondary))
              .font(.caption2)
              .foregroundStyle(WatchPalette.secondary)
              .lineLimit(1).minimumScaleFactor(0.7)
              // Centred: the bottom corners are where the screen curves in.
              .frame(maxWidth: .infinity)
          }
        }

        // Only said when it matters: the numbers are from a while ago.
        if let at = s.updatedAt, Date().timeIntervalSince(at) > 3 * 60 * 60 {
          Text("From your iPhone, \(at, format: .relative(presentation: .named))")
            .font(.caption2)
            .foregroundStyle(WatchPalette.secondary)
        }
      }
      .scenePadding(.horizontal)
    }
    .scrollBounceBehavior(.basedOnSize)
    .navigationTitle("Today")
  }

  private var ringSize: CGFloat { WKInterfaceDevice.current().screenBounds.width * 0.29 }

  private func leftLine(_ s: WatchSnapshot) -> String {
    if s.capacityLeft != nil, let morning = s.capacityMorning { return "left of \(morning)" }
    return s.capacityScore == nil ? "Not yet today" : s.capacityLabel.capitalized
  }

  /// The next thing with a time: from the day's plan (with what it takes),
  /// else the calendar's next event.
  private func nextItem(_ s: WatchSnapshot) -> (title: String, start: Date, cost: Int?)? {
    let now = Date()
    if let item = s.dayItems.first(where: { ($0.start ?? .distantPast) > now }), let start = item.start {
      return (item.title, start, item.cost)
    }
    return s.nextEvent.map { ($0.title, $0.start, nil) }
  }

  private func nextCard(_ title: String, at start: Date, cost: Int?) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 4) {
        // No AM/PM: with it the line doesn't fit beside the cost on 40 mm.
        Text("Next · \(start, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())")
          .foregroundStyle(WatchPalette.secondary)
          .lineLimit(1).minimumScaleFactor(0.7)
        Spacer(minLength: 0)
        if let cost, cost > 0 {
          Text("takes \(cost)").foregroundStyle(WatchPalette.capacity).fixedSize()
        }
      }
      .font(.caption2.weight(.semibold))
      Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10).padding(.vertical, 5)
    .background(WatchPalette.tile, in: RoundedRectangle(cornerRadius: 14))
  }

  private func fixCard(_ fix: WatchSnapshot.Fix) -> some View {
    let done = moved == fix.priorityId
    return VStack(alignment: .leading, spacing: 6) {
      VStack(alignment: .leading, spacing: 1) {
        // One text, so a narrow watch shrinks it rather than cutting it.
        (Text(done ? "Moved" : "Fix").foregroundStyle(WatchPalette.secondary)
          + Text(fix.saved > 0 ? " · gives \(fix.saved) back" : "").foregroundStyle(WatchPalette.capacity))
          .font(.caption2.weight(.semibold))
          .lineLimit(1).minimumScaleFactor(0.7)
        Text(fix.title).font(.footnote.weight(.semibold)).lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10).padding(.vertical, 5)
      .background(WatchPalette.tile, in: RoundedRectangle(cornerRadius: 14))
      if !done {
        // A slim pill, not the system button: with it the short state fits
        // the screen without scrolling.
        Button {
          moved = fix.priorityId
          WKInterfaceDevice.current().play(.success)
          WatchActions.send("movePriority", ["priorityId": fix.priorityId, "day": fix.day])
        } label: {
          Text("Move to tomorrow")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(WatchPalette.capacity)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(WatchPalette.capacity.opacity(0.2), in: Capsule())
        }
        .buttonStyle(.plain)
      }
    }
  }
}

// MARK: Rest of today

/// What's still ahead, each with what it takes. A tap ticks a priority off
/// and the phone saves it.
private struct DayPage: View {
  let snapshot: WatchSnapshot
  @State private var ticked = WatchActions.tickedIds

  var body: some View {
    let items = rows
    ScrollView {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Text("Now · \(Date(), format: .dateTime.hour().minute())")
            .font(.caption2.weight(.bold)).foregroundStyle(Self.nowColor).fixedSize()
          Rectangle().fill(Self.nowColor).frame(height: 1.5)
        }
        if items.isEmpty {
          Text("Nothing left today")
            .font(.footnote)
            .foregroundStyle(WatchPalette.secondary)
            .padding(.vertical, 6)
        }
        ForEach(items) { item in
          row(item)
        }
        if let booked = snapshot.capacityBooked, let tonight = snapshot.capacityByTonight {
          (Text("\(booked) booked · ").foregroundStyle(WatchPalette.secondary)
            + Text(tonight < 0 ? "short by \(-tonight)" : "\(tonight) by tonight")
              .foregroundStyle(tonight < 0 ? WatchPalette.short : WatchPalette.demand))
            .font(.caption2.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
            .padding(.top, 2)
        }
      }
      .scenePadding(.horizontal)
    }
    .scrollBounceBehavior(.basedOnSize)
    .navigationTitle("Rest of today")
  }

  private static let nowColor = Color(red: 0.94, green: 0.63, blue: 0.19)

  /// The phone's priced plan, else (not live yet) today's events and
  /// priorities as they are.
  private var rows: [WatchSnapshot.DayItem] {
    if !snapshot.dayItems.isEmpty || snapshot.capacityLeft != nil { return snapshot.dayItems }
    let now = Date()
    let calendar = Calendar.current
    let events = snapshot.events
      .filter { calendar.isDate($0.start, inSameDayAs: now) && $0.end > now }
      .map { (title: $0.title, start: Optional($0.start), end: Optional($0.end), id: String?.none) }
    let priorities = snapshot.priorities.filter { !$0.completed }
      .map { (title: $0.title, start: $0.start, end: $0.start?.addingTimeInterval(30 * 60), id: Optional($0.id)) }
    return (events + priorities)
      .sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
      .enumerated()
      .map { .init(id: $0.offset, title: $0.element.title, start: $0.element.start, end: $0.element.end,
                   cost: 0, priorityId: $0.element.id) }
  }

  @ViewBuilder private func row(_ item: WatchSnapshot.DayItem) -> some View {
    let done = item.priorityId.map(ticked.contains) ?? false
    // Two lines, so a title keeps the full width on a 40 mm watch.
    let label = VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 4) {
        Group {
          if let start = item.start, let end = item.end, start <= Date() {
            // Already under way.
            Text("Until \(end, format: .dateTime.hour().minute())")
          } else if let start = item.start {
            Text(start, format: .dateTime.hour().minute())
          } else {
            Text("Any time")
          }
        }
        .foregroundStyle(WatchPalette.secondary)
        Spacer(minLength: 0)
        if item.cost > 0 {
          Text("−\(item.cost)").foregroundStyle(WatchPalette.demand)
        }
      }
      .font(.caption2.weight(.semibold)).monospacedDigit().lineLimit(1)
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        if item.priorityId != nil {
          Image(systemName: done ? "checkmark.circle.fill" : "circle")
            .font(.footnote)
            .foregroundStyle(done ? WatchPalette.capacity : WatchPalette.secondary)
        }
        Text(item.title)
          .font(.footnote.weight(.semibold))
          .strikethrough(done)
          .foregroundStyle(done ? WatchPalette.secondary : .primary)
          .lineLimit(2)
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(WatchPalette.tile, in: RoundedRectangle(cornerRadius: 14))
    if let id = item.priorityId, !done {
      Button { tick(id) } label: { label }.buttonStyle(.plain)
    } else {
      label
    }
  }

  /// One way only: unticking stays on the phone.
  private func tick(_ id: String) {
    ticked.insert(id)
    // Kept only until the phone's list shows it done.
    let open = Set(snapshot.priorities.filter { !$0.completed }.map(\.id))
    WatchActions.tickedIds = ticked.intersection(open.union([id]))
    WKInterfaceDevice.current().play(.success)
    WatchActions.send("taskDone", ["priorityId": id, "day": WatchSnapshot.dayKey(Date())])
  }
}

// MARK: Do

private struct DoPage: View {
  @EnvironmentObject private var resets: ResetScheduler
  let snapshot: WatchSnapshot
  @Binding var showMood: Bool
  @Binding var showWorkouts: Bool

  var body: some View {
    ScrollView {
      VStack(spacing: 5) {
        action("Take a minute", "Breathing", icon: "wind", color: WatchPalette.capacity) {
          resets.resetRequested = true
        }
        action("Mood", "Check in", icon: "face.smiling", color: WatchPalette.demand) {
          showMood = true
        }
        action("Workout", snapshot.workouts.isEmpty ? "Start one" : "\(snapshot.workouts.count) saved",
               icon: "dumbbell.fill", color: Color(red: 0.36, green: 0.79, blue: 0.65)) {
          showWorkouts = true
        }
      }
      .scenePadding(.horizontal)
    }
    .scrollBounceBehavior(.basedOnSize)
    .navigationTitle("Do")
  }

  private func action(
    _ title: String, _ detail: String, icon: String, color: Color, run: @escaping () -> Void
  ) -> some View {
    Button(action: run) {
      HStack(spacing: 8) {
        Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(color).frame(width: 24)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
          Text(detail).font(.caption2).foregroundStyle(WatchPalette.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(WatchPalette.tile, in: RoundedRectangle(cornerRadius: 16))
    }
    .buttonStyle(.plain)
  }
}
