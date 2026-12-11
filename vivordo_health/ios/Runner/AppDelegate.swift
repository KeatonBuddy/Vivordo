import ActivityKit
import AppIntents
import Flutter
import HealthKit
import UIKit
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let workoutActivities = WorkoutLiveActivityManager()
  private var workoutActivityChannel: FlutterMethodChannel?
  private var homeWidgetChannel: FlutterMethodChannel?
  private var vo2MaxChannel: FlutterMethodChannel?
  private let vo2MaxReader = Vo2MaxReader()
  private let sleepObserver = SleepObserver()
  /// One at a time: two snapshots a few milliseconds apart (a priority moved
  /// to tomorrow changes both days) must not interleave their keys.
  private static let snapshotQueue = DispatchQueue(label: "com.vivordo.health.snapshot", qos: .utility)
  private var pendingWorkoutLaunch = false
  private var pendingWidgetDestination: String?
  // The Capacity Live Activity's push tokens ("start", "activity", "day"),
  // and Dart's request waiting for the next change
  // (HomeWidgetService.watchCapacityActivityTokens).
  private var capacityTokens: [String: String] = [:]
  private var capacityTokensWaiter: (seen: String, result: FlutterResult)?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if let url = launchOptions?[.url] as? URL {
      if isWorkoutActivityURL(url) {
        pendingWorkoutLaunch = true
      } else if let destination = widgetDestination(from: url) {
        pendingWidgetDestination = destination
      }
    }
    let launched = super.application(
      application,
      didFinishLaunchingWithOptions: launchOptions
    )

    // App Shortcut phrases are cached by iOS across app upgrades. Refresh the
    // catalog so renamed or corrected Siri phrases become active immediately.
    VivordoAppShortcuts.updateAppShortcutParameters()

    UNUserNotificationCenter.current().delegate = self
    application.registerForRemoteNotifications()
    // HealthKit only delivers in the background to queries started at launch.
    sleepObserver.start()
    // Mirror the Siri/widget snapshot to the paired watch.
    WatchSnapshotBridge.shared.activate()
    WatchSnapshotBridge.shared.onAction = { [weak self] in
      self?.homeWidgetChannel?.invokeMethod("watchAction", arguments: nil)
    }

    return launched
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
      let channel = FlutterMethodChannel(
        name: "com.vivordo.health/workout_activity",
        binaryMessenger: engineBridge.applicationRegistrar.messenger()
      )
      workoutActivityChannel = channel
      channel.setMethodCallHandler { [weak self] call, result in
        self?.handleWorkoutActivity(call, result: result)
      }

      // VO₂ max (cardio fitness) from Apple Watch. The health plugin can't
      // read it, so it's read here (Physical Health, docs/scores.md).
      let vo2Channel = FlutterMethodChannel(
        name: "com.vivordo.health/vo2_max",
        binaryMessenger: engineBridge.applicationRegistrar.messenger()
      )
      vo2MaxChannel = vo2Channel
      vo2Channel.setMethodCallHandler { [weak self] call, result in
        guard call.method == "read",
              let days = (call.arguments as? [String: Any])?["days"] as? Int
        else {
          result(FlutterMethodNotImplemented)
          return
        }
        self?.vo2MaxReader.read(days: days) { samples in
          DispatchQueue.main.async { result(samples) }
        }
      }

      let sleepChannel = FlutterMethodChannel(
        name: "com.vivordo.health/sleep_observer",
        binaryMessenger: engineBridge.applicationRegistrar.messenger()
      )
      sleepChannel.setMethodCallHandler { [weak self] call, result in
        guard call.method == "ready" else {
          result(FlutterMethodNotImplemented)
          return
        }
        self?.sleepObserver.attach(sleepChannel)
        result(nil)
      }

      // Reduce Transparency, which Flutter doesn't expose: the glass tab
      // bar goes solid while it's on (ReduceTransparency in Dart).
      let accessibilityChannel = FlutterMethodChannel(
        name: "com.vivordo.health/accessibility",
        binaryMessenger: engineBridge.applicationRegistrar.messenger()
      )
      accessibilityChannel.setMethodCallHandler { call, result in
        guard call.method == "reduceTransparency" else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(UIAccessibility.isReduceTransparencyEnabled)
      }
      NotificationCenter.default.addObserver(
        forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
        object: nil,
        queue: .main
      ) { _ in
        accessibilityChannel.invokeMethod(
          "reduceTransparency",
          arguments: UIAccessibility.isReduceTransparencyEnabled
        )
      }

      let widgetChannel = FlutterMethodChannel(
        name: "com.vivordo.health/home_widgets",
        binaryMessenger: engineBridge.applicationRegistrar.messenger()
      )
      homeWidgetChannel = widgetChannel
      watchCapacityActivityTokens()
      widgetChannel.setMethodCallHandler { [weak self] call, result in
        if call.method == "consumeWidgetLaunch" {
          result(self?.pendingWidgetDestination)
          return
        }
        if call.method == "completeWidgetLaunch" {
          let destination = call.arguments as? String
          if destination == self?.pendingWidgetDestination {
            self?.pendingWidgetDestination = nil
          }
          result(nil)
          return
        }
        // Check-ins tapped on the Mood widget (LogMoodIntent). Each sits under
        // its own key, so a tap and an upload never overwrite each other.
        if call.method == "pendingMoodCheckIns" {
          result(Self.queued(prefix: "pendingMood."))
          return
        }
        if call.method == "removeMoodCheckIns",
           let ids = call.arguments as? [String] {
          Self.remove(ids, prefix: "pendingMood.")
          WidgetCenter.shared.reloadTimelines(ofKind: "VivordoMood")
          result(nil)
          return
        }
        // Things done on the watch (WatchSnapshotBridge), same shape.
        if call.method == "pendingWatchActions" {
          result(Self.queued(prefix: "pendingWatch."))
          return
        }
        if call.method == "removeWatchActions",
           let ids = call.arguments as? [String] {
          Self.remove(ids, prefix: "pendingWatch.")
          result(nil)
          return
        }
        if call.method == "capacityActivityTokens" {
          self?.awaitCapacityTokens(seen: call.arguments as? String ?? "", result: result)
          return
        }
        if call.method == "capacityActivityPush" {
          Task {
            let info = await CapacityLiveActivityManager.shared.pushInfo()
            await MainActor.run { result(info) }
          }
          return
        }
        if call.method == "updateSnapshot",
           let values = call.arguments as? [String: Any] {
          let changedKeys = Set(values.keys)
          Self.snapshotQueue.async {
            guard let defaults = UserDefaults(suiteName: "group.com.vivordo.health") else {
              DispatchQueue.main.async { result(nil) }
              return
            }
            values.forEach { defaults.set($0.value, forKey: $0.key) }
            WidgetCenter.shared.reloadTimelines(ofKind: "VivordoDayDashboard")
            if !changedKeys.isDisjoint(with: ["dashboardEvents", "dashboardPriorities", "dashboardCalendarConnected"]) {
              WidgetCenter.shared.reloadTimelines(ofKind: "VivordoTodayAgenda")
            }
            defaults.set(Date().timeIntervalSince1970, forKey: "updatedAt")
            WatchSnapshotBridge.shared.push()

            let stressKeys: Set<String> = ["stressScore"]
            let capacityKeys: Set<String> = [
              "capacityScore", "capacityDelta", "capacityLabel", "capacityNote",
              "capacityDay", "dashboardHasCapacity",
              "capacityLeftDay", "capacityLeftMorning", "capacityLeftTimes",
              "capacityLeftValues", "capacityByTonight", "capacityBlocks",
              "capacityActivityEnabled",
            ]
            let fitnessKeys: Set<String> = [
              "steps", "stepsGoal", "activeCalories", "activeCaloriesGoal",
              "exerciseMinutes", "exerciseGoal",
            ]
            let calendarKeys: Set<String> = ["calendarEvents"]
            let moodKeys: Set<String> = [
              "moodAccount", "moodDay", "moodTodayCount", "moodLastScore", "moodLastAt",
            ]

            if !changedKeys.isDisjoint(with: stressKeys) {
              WidgetCenter.shared.reloadTimelines(ofKind: "VivordoStressScore")
            }
            if !changedKeys.isDisjoint(with: capacityKeys) {
              WidgetCenter.shared.reloadTimelines(ofKind: "VivordoWellnessScore")
              Task { await CapacityLiveActivityManager.shared.sync(defaults) }
            }
            if !changedKeys.isDisjoint(with: fitnessKeys) {
              WidgetCenter.shared.reloadTimelines(ofKind: "VivordoFitnessRings")
            }
            if !changedKeys.isDisjoint(with: calendarKeys) {
              WidgetCenter.shared.reloadTimelines(ofKind: "VivordoCalendar")
            }
            if !changedKeys.isDisjoint(with: moodKeys) {
              WidgetCenter.shared.reloadTimelines(ofKind: "VivordoMood")
            }

            DispatchQueue.main.async { result(nil) }
          }
          return
        }
        result(FlutterMethodNotImplemented)
      }
  }

  /// App-group entries queued under `prefix`, each with its key as `id`.
  private static func queued(prefix: String) -> [[String: Any]] {
    let defaults = UserDefaults(suiteName: "group.com.vivordo.health")
    return (defaults?.dictionaryRepresentation() ?? [:])
      .compactMap { key, value -> [String: Any]? in
        guard key.hasPrefix(prefix), var entry = value as? [String: Any] else { return nil }
        entry["id"] = key
        return entry
      }
  }

  private static func remove(_ ids: [String], prefix: String) {
    let defaults = UserDefaults(suiteName: "group.com.vivordo.health")
    ids.filter { $0.hasPrefix(prefix) }.forEach { defaults?.removeObject(forKey: $0) }
  }

  private func deliverPendingWidgetDestination() {
    guard let destination = pendingWidgetDestination,
          let homeWidgetChannel else { return }
    homeWidgetChannel.invokeMethod("widgetTapped", arguments: destination) { [weak self] result in
      if result as? Bool == true,
         self?.pendingWidgetDestination == destination {
        self?.pendingWidgetDestination = nil
      }
    }
  }

  /// Portrait only, except on iPhone Duo, which opens into landscape. Both
  /// Duo displays are about 1:1.42; every other iPhone is over 2:1.
  override func application(
    _ application: UIApplication,
    supportedInterfaceOrientationsFor window: UIWindow?
  ) -> UIInterfaceOrientationMask {
    let size = (window?.screen ?? UIScreen.main).bounds.size
    let ratio = max(size.width, size.height) / min(size.width, size.height)
    return ratio < 1.6 ? .allButUpsideDown : .portrait
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleVivordoURL(url) { return true }
    return super.application(app, open: url, options: options)
  }

  @discardableResult
  func handleVivordoURL(_ url: URL, notify: Bool = true) -> Bool {
    if let destination = widgetDestination(from: url) {
      pendingWidgetDestination = destination
      if notify { homeWidgetChannel?.invokeMethod("widgetTapped", arguments: destination) }
      return true
    }
    guard isWorkoutActivityURL(url) else {
      return false
    }
    pendingWorkoutLaunch = true
    if notify { workoutActivityChannel?.invokeMethod("workoutActivityTapped", arguments: nil) }
    return true
  }

  private var capacityTokensSignature: String {
    ["start", "activity", "day"].map { capacityTokens[$0] ?? "" }.joined(separator: "|")
  }

  /// Answers at once when the tokens differ from the ones Dart has [seen],
  /// otherwise when they next change.
  private func awaitCapacityTokens(seen: String, result: @escaping FlutterResult) {
    capacityTokensWaiter?.result(nil)
    capacityTokensWaiter = nil
    if capacityTokensSignature != seen {
      result(capacityTokens.merging(["signature": capacityTokensSignature]) { $1 })
    } else {
      capacityTokensWaiter = (seen, result)
    }
  }

  private func setCapacityTokens(_ values: [String: String]) {
    capacityTokens.merge(values) { $1 }
    guard let waiter = capacityTokensWaiter, capacityTokensSignature != waiter.seen else { return }
    capacityTokensWaiter = nil
    waiter.result(capacityTokens.merging(["signature": capacityTokensSignature]) { $1 })
  }

  /// Follows the Capacity Live Activity's push tokens for the app's life:
  /// the one the server starts it with, and each activity's own for its
  /// updates. When the server's push starts one, iOS wakes the app in the
  /// background to hand over that activity's token here.
  private func watchCapacityActivityTokens() {
    let hex = { (token: Data) in token.map { String(format: "%02x", $0) }.joined() }
    Task {
      for await token in Activity<CapacityActivityAttributes>.pushToStartTokenUpdates {
        let value = hex(token)
        DispatchQueue.main.async { self.setCapacityTokens(["start": value]) }
      }
    }
    let watch = { (activity: Activity<CapacityActivityAttributes>) in
      let day = activity.attributes.day
      // However it started, it's that day's: the app doesn't start another.
      UserDefaults(suiteName: "group.com.vivordo.health")?.set(day, forKey: "capacityActivityDay")
      Task {
        for await token in activity.pushTokenUpdates {
          let value = hex(token)
          DispatchQueue.main.async { self.setCapacityTokens(["activity": value, "day": day]) }
        }
      }
    }
    Activity<CapacityActivityAttributes>.activities.forEach { watch($0) }
    Task {
      for await activity in Activity<CapacityActivityAttributes>.activityUpdates { watch(activity) }
    }
  }

  private func isWorkoutActivityURL(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "com.vivordo.health" &&
      url.host?.lowercased() == "fitness"
  }

  private func widgetDestination(from url: URL) -> String? {
    guard url.scheme?.lowercased() == "com.vivordo.health",
          url.host?.lowercased() == "widget" else {
      return nil
    }
    let destination = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    return [
      "home", "capacity", "fitness", "calendar", "myday", "mood", "workout",
      "stress", "sleep", "heartrate", "steps"
    ].contains(destination) ? destination : nil
  }

  private func handleWorkoutActivity(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "consumeWorkoutLaunch" {
      let shouldOpen = pendingWorkoutLaunch
      pendingWorkoutLaunch = false
      result(shouldOpen)
      return
    }
    let arguments = call.arguments as? [String: Any] ?? [:]
    let title = (arguments["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let safeTitle = title?.isEmpty == false ? title! : "Workout"
    let exerciseCount = arguments["exerciseCount"] as? Int ?? 0

    Task {
      do {
        switch call.method {
        case "start":
          guard let startedAtMilliseconds = arguments["startedAt"] as? NSNumber else {
            throw WorkoutActivityError.invalidStartDate
          }
          let startedAt = Date(
            timeIntervalSince1970: startedAtMilliseconds.doubleValue / 1000
          )
          try await workoutActivities.start(
            startedAt: startedAt,
            title: safeTitle,
            exerciseCount: exerciseCount
          )
        case "update":
          await workoutActivities.update(title: safeTitle, exerciseCount: exerciseCount)
        case "end":
          await workoutActivities.end()
        default:
          await MainActor.run { result(FlutterMethodNotImplemented) }
          return
        }
        await MainActor.run { result(nil) }
      } catch {
        await MainActor.run {
          result(
            FlutterError(
              code: "workout_activity_error",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
      }
    }
  }
}

// Kept in this compiled source file so both device and simulator targets include it.
class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    // Queue cold-start destinations before Flutter initializes its channels.
    let app = UIApplication.shared.delegate as? AppDelegate
    for context in connectionOptions.urlContexts {
      app?.handleVivordoURL(context.url, notify: false)
    }
    // Preserve Flutter/plugin delivery, including authentication callbacks.
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let app = UIApplication.shared.delegate as? AppDelegate
    let remaining = Set(URLContexts.filter { app?.handleVivordoURL($0.url) != true })
    if !remaining.isEmpty { super.scene(scene, openURLContexts: remaining) }
  }
}

/// Reads Apple Watch VO₂ max samples. Asks for read access the first time
/// (HealthKit shows its sheet once); returns [] when unavailable or denied,
/// since HealthKit never reveals whether read access was refused.
private final class Vo2MaxReader {
  private let store = HKHealthStore()
  private let type = HKQuantityType(.vo2Max)
  private let unit = HKUnit(from: "ml/kg*min")

  func read(days: Int, completion: @escaping ([[String: Any]]) -> Void) {
    guard HKHealthStore.isHealthDataAvailable() else { return completion([]) }
    store.requestAuthorization(toShare: [], read: [type]) { [weak self] _, _ in
      guard let self else { return completion([]) }
      let start = Calendar.current.date(byAdding: .day, value: -days, to: Date())
      let predicate = HKQuery.predicateForSamples(
        withStart: start, end: Date(), options: .strictStartDate
      )
      let query = HKSampleQuery(
        sampleType: self.type,
        predicate: predicate,
        limit: HKObjectQueryNoLimit,
        sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: true)]
      ) { _, samples, _ in
        completion((samples as? [HKQuantitySample] ?? []).map {
          [
            "date": $0.endDate.timeIntervalSince1970 * 1000,
            "value": $0.quantity.doubleValue(for: self.unit),
          ]
        })
      }
      self.store.execute(query)
    }
  }
}

/// Wakes Vivordo when new sleep reaches the iPhone's Health store (from
/// Apple Watch, or any app writing sleep), so last night shows up without
/// opening Apple Health. Dart syncs it (HealthService.listenForNewSleep).
/// HealthKit stops waking an app that doesn't call the completion handler,
/// so each one is called when Dart replies, or after 25 seconds at most.
private final class SleepObserver {
  private let store = HKHealthStore()
  private let type = HKCategoryType(.sleepAnalysis)
  private var channel: FlutterMethodChannel?
  private var waiting: [() -> Void] = []
  private var syncing = false
  private var started = false

  func start() {
    guard HKHealthStore.isHealthDataAvailable() else { return }
    let query = HKObserverQuery(sampleType: type, predicate: nil) {
      [weak self] _, completion, error in
      DispatchQueue.main.async {
        guard let self, error == nil else { return completion() }
        // HealthKit calls once as the query starts. On a normal open the
        // launch sync already reads sleep; in the background that first call
        // is the new-sleep wake, so it still syncs.
        if !self.started {
          self.started = true
          if UIApplication.shared.applicationState != .background {
            return completion()
          }
        }
        var called = false
        let done = {
          guard !called else { return }
          called = true
          completion()
        }
        self.waiting.append(done)
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: done)
        self.syncIfReady()
      }
    }
    store.execute(query)
    store.enableBackgroundDelivery(for: type, frequency: .immediate) { _, _ in }
  }

  /// Called once Dart has its handler, which may be after the first wake.
  func attach(_ channel: FlutterMethodChannel) {
    self.channel = channel
    syncIfReady()
  }

  private func syncIfReady() {
    guard let channel, !syncing, !waiting.isEmpty else { return }
    syncing = true
    let batch = waiting
    waiting = []
    channel.invokeMethod("sleepChanged", arguments: nil) { [weak self] _ in
      batch.forEach { $0() }
      self?.syncing = false
      self?.syncIfReady()
    }
  }
}

private enum WorkoutActivityError: LocalizedError {
  case invalidStartDate
  case activitiesDisabled

  var errorDescription: String? {
    switch self {
    case .invalidStartDate:
      return "The workout start date was invalid."
    case .activitiesDisabled:
      return "Live Activities are disabled for Vivordo."
    }
  }
}

@available(iOS 16.1, *)
private final class WorkoutLiveActivityManager {
  private var lastAppliedState: WorkoutActivityAttributes.ContentState?

  private func state(title: String, exerciseCount: Int) -> WorkoutActivityAttributes.ContentState {
    WorkoutActivityAttributes.ContentState(
      title: title,
      exerciseCount: exerciseCount,
      status: "Workout in progress"
    )
  }

  func start(startedAt: Date, title: String, exerciseCount: Int) async throws {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      throw WorkoutActivityError.activitiesDisabled
    }

    let contentState = state(title: title, exerciseCount: exerciseCount)
    if let existing = Activity<WorkoutActivityAttributes>.activities.first {
      await existing.update(using: contentState)
      lastAppliedState = contentState
      return
    }

    let attributes = WorkoutActivityAttributes(startedAt: startedAt)
    _ = try Activity.request(
      attributes: attributes,
      contentState: contentState,
      pushType: nil
    )
    lastAppliedState = contentState
  }

  func update(title: String, exerciseCount: Int) async {
    let contentState = state(title: title, exerciseCount: exerciseCount)
    // Skip redundant ActivityKit calls when nothing actually changed —
    // each update consumes part of iOS's per-Live-Activity update budget.
    guard contentState != lastAppliedState else { return }
    for activity in Activity<WorkoutActivityAttributes>.activities {
      await activity.update(using: contentState)
    }
    lastAppliedState = contentState
  }

  func end() async {
    let finalState = WorkoutActivityAttributes.ContentState(
      title: "Workout complete",
      exerciseCount: 0,
      status: "Finished"
    )
    for activity in Activity<WorkoutActivityAttributes>.activities {
      await activity.end(using: finalState, dismissalPolicy: .immediate)
    }
    lastAppliedState = nil
  }
}


/// Keeps the Capacity Live Activity in step with what the app last sent the
/// widgets (the capacityLeft… and capacityBlocks keys). An actor, so two
/// updates landing together can't each start one.
@available(iOS 16.2, *)
private actor CapacityLiveActivityManager {
  static let shared = CapacityLiveActivityManager()

  func sync(_ defaults: UserDefaults) async {
    let now = Date()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let today = formatter.string(from: now)
    let activities = Activity<CapacityActivityAttributes>.activities

    // Settings > Capacity on Lock Screen, on unless switched off.
    if defaults.object(forKey: "capacityActivityEnabled") as? Bool == false {
      for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
      // Switched back on, it starts again the same day.
      defaults.removeObject(forKey: "capacityActivityDay")
      return
    }
    let leftDay = defaults.string(forKey: "capacityLeftDay") ?? ""
    guard leftDay == today, let state = Self.state(defaults, at: now) else {
      // Signed out (cleared) ends them all. With only an earlier day's
      // numbers, today's stays: the server started it this morning, before
      // the app had anything for today.
      for activity in activities where leftDay.isEmpty || activity.attributes.day != today {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
      return
    }
    let content = ActivityContent(state: state, staleDate: state.nextChange(after: now))
    var live = false
    for activity in activities {
      if activity.attributes.day == today {
        await activity.update(content)
        live = true
      } else {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
    // Once a day: if it's gone after that, it was swiped away or iOS ended
    // it (8 hours), and it stays gone until tomorrow.
    guard !live, defaults.string(forKey: "capacityActivityDay") != today,
          ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    // Only works from the foreground; a background update tries again later.
    if (try? Activity.request(
      attributes: CapacityActivityAttributes(day: today),
      content: content,
      // A token, so the server can update it while the app is closed.
      pushType: .token
    )) != nil {
      defaults.set(today, forKey: "capacityActivityDay")
    }
  }

  /// The running activity's push token (hex) and today's state exactly as
  /// iOS decodes one from a push, for the server's updates
  /// (functions/capacity_activity.js). The state is built from what the app
  /// last sent, not read back from the activity, so it can't be one update
  /// behind. The token arrives a moment after the activity starts (longer on
  /// a busy phone), so this waits for it; nil when there's no activity.
  func pushInfo() async -> [String: String]? {
    guard let defaults = UserDefaults(suiteName: "group.com.vivordo.health"),
          let state = Self.state(defaults, at: Date()),
          let data = try? JSONEncoder().encode(state),
          let json = String(data: data, encoding: .utf8) else { return nil }
    for attempt in 0..<60 {
      let activity = Activity<CapacityActivityAttributes>.activities.first
      if let token = activity?.pushToken {
        return ["token": token.map { String(format: "%02x", $0) }.joined(), "state": json]
      }
      // A second for sync() to have started one, fifteen for its token.
      if activity == nil && attempt >= 4 { return nil }
      try? await Task.sleep(nanoseconds: 250_000_000)
    }
    return nil
  }

  private static func state(
    _ defaults: UserDefaults,
    at now: Date
  ) -> CapacityActivityAttributes.ContentState? {
    let morning = defaults.integer(forKey: "capacityLeftMorning")
    guard morning > 0,
          let times = defaults.array(forKey: "capacityLeftTimes") as? [NSNumber],
          let values = defaults.array(forKey: "capacityLeftValues") as? [NSNumber],
          !times.isEmpty, times.count == values.count else { return nil }
    // The path steps down as the plan happens: the last step reached.
    let reached = Array(zip(times, values)).last { $0.0.doubleValue / 1_000 <= now.timeIntervalSince1970 }
    let blocks = (defaults.array(forKey: "capacityBlocks") as? [[String: Any]] ?? [])
      .compactMap { block -> CapacityActivityAttributes.Block? in
        guard let title = block["title"] as? String,
              let start = block["startAt"] as? NSNumber,
              let end = block["endAt"] as? NSNumber else { return nil }
        return CapacityActivityAttributes.Block(
          title: String(title.prefix(40)),
          start: Date(timeIntervalSince1970: start.doubleValue / 1_000),
          end: Date(timeIntervalSince1970: end.doubleValue / 1_000),
          level: block["level"] as? String ?? "moderate"
        )
      }
    return CapacityActivityAttributes.ContentState(
      left: max(0, (reached?.1 ?? values[0]).intValue),
      morning: morning,
      byTonight: defaults.integer(forKey: "capacityByTonight"),
      // An activity's state is capped at 4 KB.
      blocks: Array(blocks.prefix(24))
    )
  }
}
