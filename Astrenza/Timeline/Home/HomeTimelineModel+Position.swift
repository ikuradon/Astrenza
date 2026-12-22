import Foundation
import TimelineSources

// MARK: - The reading position while Home is on screen

extension HomeTimelineModel {
  /// Saves the reading position every few seconds while Home is on screen, when it changed: the saves on leaving never run
  /// for an app that ends in the foreground (a crash, a device out of power), and the next launch would come back to the
  /// place of the last time Home was left. Runs until its task is cancelled. `pause`: a test's steps instead of time.
  func savePositionWhileShown(
    pause: () async throws -> Void = { try await Task.sleep(for: .seconds(5)) }
  ) async {
    var saved: HomeSavedPosition?
    while (try? await pause()) != nil {
      guard let position = source?.savedPosition, position != saved else { continue }
      saved = position
      savePosition()
    }
  }
}
