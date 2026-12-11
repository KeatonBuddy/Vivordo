import SwiftUI

@main
struct VivordoWatchApp: App {
  @StateObject private var store = WatchSnapshotStore.shared
  @StateObject private var resets = ResetScheduler.shared
  @StateObject private var workout = WorkoutSession.shared

  init() {
    ResetScheduler.shared.start()
    // Up even for a background launch (a notification's Move it), so what
    // the watch did still reaches the phone.
    _ = WatchSnapshotStore.shared
  }

  var body: some Scene {
    WindowGroup {
      // A workout takes over the app until Done, as Apple's Workout app does.
      Group {
        if workout.isActive {
          WorkoutView()
        } else {
          NavigationStack {
            TodayView()
          }
        }
      }
      .environmentObject(store)
      .environmentObject(resets)
      .environmentObject(workout)
      .sheet(isPresented: $resets.resetRequested) {
        ResetView(next: store.snapshot?.nextEvent) { resets.resetRequested = false }
      }

    }
  }
}
