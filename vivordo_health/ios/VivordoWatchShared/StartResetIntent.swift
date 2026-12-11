import AppIntents
import Foundation

/// "Take a minute" from the Smart Stack, Control Centre or the Action button:
/// opens the watch app, which starts the reset when it sees the note this
/// leaves in the app group (ResetScheduler.openIfAsked).
struct StartResetIntent: AppIntent {
  static let title: LocalizedStringResource = "Take a minute"
  static let openAppWhenRun = true
  static let requestedAtKey = "resetRequestedAt"

  func perform() async throws -> some IntentResult {
    UserDefaults(suiteName: WatchSnapshot.appGroup)?
      .set(Date().timeIntervalSince1970, forKey: Self.requestedAtKey)
    return .result()
  }
}
