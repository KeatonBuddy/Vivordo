import HealthKit
import SwiftUI
import WatchKit

/// One minute of guided breathing, a tap on every turn of breath, then how the
/// heart rate settled. The result goes to the phone, which saves it.
struct ResetView: View {
  let next: WatchSnapshot.Event?
  let onDone: () -> Void

  @StateObject private var heart = HeartRateReader()
  @State private var secondsLeft = ResetView.total
  @State private var inhale = true
  @State private var finished = false
  @State private var startRate: Int?
  @State private var endRate: Int?

  static let total = 60
  private static let half = 5  // seconds in, seconds out
  private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    Group {
      if finished { done } else { breathing }
    }
    .onAppear { heart.start() }
    .onDisappear { heart.stop() }
  }

  // MARK: Breathing

  private var breathing: some View {
    VStack(spacing: 4) {
      // Sized to the space the watch leaves, so nothing meets the corners
      // or the caption on a 40 mm screen.
      ZStack {
        Circle().fill(Color(white: 0.16))
        // The animation sits on the circles alone so the words swap the moment
        // the circle starts moving, not when it arrives. Both moving circles
        // are light, so the dark words read on either.
        Circle().fill(WatchPalette.capacity)
          .scaleEffect(inhale ? 0.92 : 0.68)
          .animation(.easeInOut(duration: Double(Self.half)), value: inhale)
        Circle().fill(Color(red: 0.85, green: 0.83, blue: 0.98))
          .scaleEffect(inhale ? 0.64 : 0.42)
          .animation(.easeInOut(duration: Double(Self.half)), value: inhale)
        VStack(spacing: 0) {
          Text(clock(secondsLeft))
            .font(.system(size: 28, weight: .bold, design: .rounded))
            .monospacedDigit()
          Text(inhale ? "Breathe in" : "Breathe out")
            .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(Color(red: 0.05, green: 0.05, blue: 0.16))
      }
      .aspectRatio(1, contentMode: .fit)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      Text(next.map { "Before \($0.title)" } ?? "Press the crown to stop")
        .font(.caption2).foregroundStyle(WatchPalette.secondary).lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .scenePadding(.horizontal)
    .onReceive(tick) { _ in step() }
    .onReceive(heart.$bpm) { bpm in
      if startRate == nil, let bpm { startRate = bpm }
    }
    .onAppear { WKInterfaceDevice.current().play(.directionUp) }
  }

  private func step() {
    // Hold the minute until Health has answered, so a first-time permission
    // sheet doesn't eat into it.
    guard !finished, heart.ready else { return }
    secondsLeft -= 1
    if secondsLeft <= 0 {
      finished = true
      endRate = heart.bpm
      heart.stop()
      WKInterfaceDevice.current().play(.success)
      send()
      return
    }
    if (Self.total - secondsLeft) % Self.half == 0 {
      inhale.toggle()
      WKInterfaceDevice.current().play(inhale ? .directionUp : .directionDown)
    }
  }

  // MARK: Done

  private var done: some View {
    ScrollView {
      VStack(spacing: 6) {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 36))
          .foregroundStyle(Color(red: 0.36, green: 0.79, blue: 0.65))
        Text("Reset done").font(.headline)
        Text(heartLine.title).font(.footnote).foregroundStyle(WatchPalette.secondary)
        if let detail = heartLine.detail {
          Text(detail).font(.footnote.weight(.semibold))
        }
        if let next, next.start > Date() {
          // The relative format brings its own "in".
          Text("\(next.title) \(next.start, format: .relative(presentation: .numeric))")
            .font(.caption2).foregroundStyle(WatchPalette.secondary).lineLimit(2)
            .multilineTextAlignment(.center)
        }
        Button("Done", action: onDone).padding(.top, 4)
      }
      .frame(maxWidth: .infinity)
      .scenePadding(.horizontal)
    }
  }

  private var heartLine: (title: String, detail: String?) {
    switch (startRate, endRate) {
    case let (s?, e?) where s != e:
      return ("Heart rate \(e < s ? "settled" : "went up")", "\(s) → \(e) bpm")
    case let (_, e?): return ("Heart rate", "\(e) bpm")
    case let (s?, _): return ("Heart rate", "\(s) bpm")
    default: return ("No heart rate reading", nil)
    }
  }

  private func send() {
    var reset: [String: Any] = ["seconds": Self.total]
    if let startRate { reset["hrStart"] = startRate }
    if let endRate { reset["hrEnd"] = endRate }
    WatchActions.send("reset", reset)
  }

  private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
}

/// Live heart rate from the watch's sensor. A mind-and-body workout session is
/// what makes the sensor read every few seconds; it is discarded at the end so
/// nothing lands in Health.
final class HeartRateReader: NSObject, ObservableObject, HKLiveWorkoutBuilderDelegate,
  HKWorkoutSessionDelegate
{
  @Published private(set) var bpm: Int?
  /// True once the sensor is running, or as soon as it is known it can't be.
  @Published private(set) var ready = false

  private let store = HKHealthStore()
  private var session: HKWorkoutSession?
  private var builder: HKLiveWorkoutBuilder?

  func start() {
    guard session == nil else { return }
    guard HKHealthStore.isHealthDataAvailable() else { return ready = true }
    let heartRate = HKQuantityType(.heartRate)
    store.requestAuthorization(toShare: [.workoutType()], read: [heartRate]) { [weak self] ok, _ in
      DispatchQueue.main.async { self?.ready = true }
      guard ok, let self else { return }
      let config = HKWorkoutConfiguration()
      config.activityType = .mindAndBody
      config.locationType = .unknown
      do {
        let session = try HKWorkoutSession(healthStore: self.store, configuration: config)
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: self.store, workoutConfiguration: config)
        builder.delegate = self
        session.delegate = self
        self.session = session
        self.builder = builder
        session.startActivity(with: Date())
        builder.beginCollection(withStart: Date()) { _, _ in }
      } catch {
        NSLog("Vivordo watch: heart rate session failed: \(error)")
      }
    }
  }

  func stop() {
    guard let session, let builder else { return }
    session.end()
    builder.endCollection(withEnd: Date()) { _, _ in builder.discardWorkout() }
    self.session = nil
    self.builder = nil
  }

  // MARK: HKLiveWorkoutBuilderDelegate

  func workoutBuilder(_ builder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
    guard types.contains(HKQuantityType(.heartRate)),
          let value = builder.statistics(for: HKQuantityType(.heartRate))?
            .mostRecentQuantity()?.doubleValue(for: .count().unitDivided(by: .minute()))
    else { return }
    DispatchQueue.main.async { self.bpm = Int(value.rounded()) }
  }

  func workoutBuilderDidCollectEvent(_ builder: HKLiveWorkoutBuilder) {}

  // MARK: HKWorkoutSessionDelegate

  func workoutSession(
    _ s: HKWorkoutSession, didChangeTo to: HKWorkoutSessionState, from: HKWorkoutSessionState,
    date: Date
  ) {}

  func workoutSession(_ s: HKWorkoutSession, didFailWithError error: Error) {
    NSLog("Vivordo watch: heart rate session error: \(error)")
  }
}
