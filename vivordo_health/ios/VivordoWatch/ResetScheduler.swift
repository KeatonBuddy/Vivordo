import Combine
import Foundation
import UserNotifications

/// Two or more meetings in a row (each starting within `MeetingRuns.gap` of
/// the previous one ending) and the meeting that follows the run, if any.
struct MeetingRun: Equatable {
  let count: Int
  let start: Date
  let end: Date
  let next: WatchSnapshot.Event?
}

enum MeetingRuns {
  static let gap: TimeInterval = 5 * 60

  /// Runs that have not ended yet, earliest first.
  static func find(in events: [WatchSnapshot.Event], now: Date) -> [MeetingRun] {
    let sorted = events.sorted { $0.start < $1.start }
    var runs: [MeetingRun] = []
    var i = 0
    while i < sorted.count {
      var end = sorted[i].end
      var j = i
      while j + 1 < sorted.count, sorted[j + 1].start.timeIntervalSince(end) <= gap {
        j += 1
        end = max(end, sorted[j].end)
      }
      if j > i, end > now {
        runs.append(MeetingRun(
          count: j - i + 1, start: sorted[i].start, end: end,
          next: j + 1 < sorted.count ? sorted[j + 1] : nil))
      }
      i = j + 1
    }
    return runs
  }

  static func body(for run: MeetingRun) -> String {
    let since = run.start.formatted(date: .omitted, time: .shortened)
    let count = "\(spelled(run.count)) meetings in a row since \(since)."
    guard let next = run.next else { return "\(count) Take a minute to reset?" }
    let at = next.start.formatted(date: .omitted, time: .shortened)
    return "\(count) Take a minute to reset before \(next.title) at \(at)?"
  }

  private static func spelled(_ n: Int) -> String {
    let f = NumberFormatter()
    f.numberStyle = .spellOut
    return (f.string(from: NSNumber(value: n)) ?? "\(n)").capitalized
  }
}

/// The watch's own notifications, rebuilt from every snapshot: a reset when a
/// run of back-to-backs ends, a heads-up before a long run, the day's close
/// at wrap-up, and once a day a nudge when the plan takes more than is left.
final class ResetScheduler: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  static let shared = ResetScheduler()
  static let category = "VIVORDO_RESET"
  static let headsUpCategory = "VIVORDO_HEADSUP"
  static let shortCategory = "VIVORDO_SHORT"

  /// True while the reset screen should be up (notification tap or button).
  @Published var resetRequested = false

  private let center = UNUserNotificationCenter.current()

  func start() {
    center.delegate = self
    center.setNotificationCategories([
      UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: []),
      UNNotificationCategory(
        identifier: Self.headsUpCategory,
        actions: [UNNotificationAction(identifier: "RESET", title: "Take a minute first", options: [.foreground])],
        intentIdentifiers: []),
      UNNotificationCategory(
        identifier: Self.shortCategory,
        actions: [
          UNNotificationAction(identifier: "MOVE", title: "Move it to tomorrow", options: []),
          UNNotificationAction(identifier: "KEEP", title: "Keep the plan", options: []),
        ],
        intentIdentifiers: []),
    ])
    center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }

  /// The Smart Stack's Take a minute button opens the app and leaves a note
  /// in the app group (StartResetIntent); picked up when the app comes up.
  func openIfAsked() {
    let defaults = UserDefaults(suiteName: WatchSnapshot.appGroup)
    let asked = defaults?.double(forKey: StartResetIntent.requestedAtKey) ?? 0
    guard asked > 0 else { return }
    defaults?.removeObject(forKey: StartResetIntent.requestedAtKey)
    if Date().timeIntervalSince1970 - asked < 15 { resetRequested = true }
  }

  /// Replaces every pending notification with what the snapshot calls for.
  func schedule(for snapshot: WatchSnapshot?, now: Date = Date()) {
    let runs = Array(MeetingRuns.find(in: snapshot?.events ?? [], now: now).prefix(8))
    // ponytail: a heads-up only for three or more in a row, two a day at most.
    let headsUps = runs.filter { $0.count >= 3 && $0.start.addingTimeInterval(-Self.headsUpLead) > now }.prefix(2)
    center.getPendingNotificationRequests { [center] requests in
      center.removePendingNotificationRequests(
        withIdentifiers: requests.map(\.identifier).filter {
          $0.hasPrefix("reset.") || $0.hasPrefix("heads.") || $0.hasPrefix("evening.")
        })
      for run in runs {
        Self.add(
          to: center, id: "reset.\(Int64(run.end.timeIntervalSince1970))", at: run.end,
          title: "Back-to-backs are over", body: MeetingRuns.body(for: run), category: Self.category)
      }
      for run in headsUps {
        let fire = run.start.addingTimeInterval(-Self.headsUpLead)
        let from = run.start.formatted(date: .omitted, time: .shortened)
        Self.add(
          to: center, id: "heads.\(Int64(run.start.timeIntervalSince1970))", at: fire,
          title: "\(run.count) in a row from \(from)",
          body: Self.headsUpBody(run, snapshot: snapshot, at: fire), category: Self.headsUpCategory)
      }
      if let s = snapshot, let wrapUp = s.wrapUp, wrapUp > now, let morning = s.capacityMorning,
         let left = WatchSnapshot.load(now: wrapUp)?.capacityLeft {
        var body = "You spent about \(max(0, morning - left)) of \(morning)."
        if let tomorrow = s.tomorrowDemand { body += " Tomorrow's plan takes about \(tomorrow)." }
        Self.add(
          to: center, id: "evening.\(WatchSnapshot.dayKey(wrapUp))", at: wrapUp,
          title: "Day's done", body: body, category: "")
      }
    }
    notifyShort(snapshot)
  }

  private static let headsUpLead: TimeInterval = 10 * 60

  private static func add(
    to center: UNUserNotificationCenter, id: String, at date: Date, title: String, body: String,
    category: String
  ) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.categoryIdentifier = category
    content.sound = .default
    let fire = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    center.add(UNNotificationRequest(
      identifier: id, content: content,
      trigger: UNCalendarNotificationTrigger(dateMatching: fire, repeats: false)))
  }

  /// What the run takes against what will be left when the heads-up fires.
  private static func headsUpBody(_ run: MeetingRun, snapshot: WatchSnapshot?, at fire: Date) -> String {
    let cost = (snapshot?.dayItems ?? [])
      .filter { item in item.start.map { $0 >= run.start && $0 < run.end } ?? false }
      .reduce(0) { $0 + $1.cost }
    guard cost > 0, let left = WatchSnapshot.load(now: fire)?.capacityLeft else {
      return "A long stretch without a break. Take a minute first?"
    }
    return "They take about \(cost). You have \(left) left\(cost <= left ? ", so there is room." : ".")"
  }

  /// Once a day, the moment the phone says the plan takes more than is left
  /// and there is a priority to move.
  private func notifyShort(_ snapshot: WatchSnapshot?) {
    guard let s = snapshot, let fix = s.fix, let tonight = s.capacityByTonight, tonight < 0,
          UserDefaults.standard.string(forKey: "shortNotifiedDay") != fix.day else { return }
    UserDefaults.standard.set(fix.day, forKey: "shortNotifiedDay")
    let content = UNMutableNotificationContent()
    content.title = "Short by \(-tonight) tonight"
    content.body = "The rest of today takes more than you have left. "
      + "Moving \(fix.title) to tomorrow gives back \(fix.saved)."
    content.categoryIdentifier = Self.shortCategory
    content.userInfo = ["priorityId": fix.priorityId, "day": fix.day]
    content.sound = .default
    center.add(UNNotificationRequest(
      identifier: "short.\(fix.day)", content: content,
      trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
  }

  // MARK: UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    // With the app up, the Now page already shows the short state and its fix.
    notification.request.content.categoryIdentifier == Self.shortCategory ? [] : [.banner, .sound]
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let content = response.notification.request.content
    switch (content.categoryIdentifier, response.actionIdentifier) {
    case (Self.category, _), (Self.headsUpCategory, "RESET"):
      await MainActor.run { resetRequested = true }
    case (Self.shortCategory, "MOVE"):
      if let id = content.userInfo["priorityId"] as? String, let day = content.userInfo["day"] as? String {
        WatchActions.send("movePriority", ["priorityId": id, "day": day])
      }
    default:
      break
    }
  }
}
