import BackgroundTasks
import Foundation

/// Asks iOS to start the app in the background, so that it can look for news (docs/spec.md, "Notifications"). When that
/// happens iOS decides.
@MainActor
struct AlertSchedule {
  /// Config/Info.plist permits it.
  nonisolated static let identifier = "\(Bundle.main.bundleIdentifier ?? "").look"
  /// From one look to the next at least.
  private nonisolated static let pause: TimeInterval = 15 * 60

  var request: () async -> Void = {}
  var cancel: () -> Void = {}

  static let system = AlertSchedule(
    request: { await submit() },
    cancel: { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) })

  /// A request takes the place of the one before. iOS wants it off the main thread. One that it does not take is no fault
  /// to show: the simulator has no scheduler, and Background App Refresh may be off, which the settings say.
  @concurrent
  private nonisolated static func submit() async {
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: pause)
    try? await BGTaskScheduler.shared.submitTaskRequest(request)
  }
}
