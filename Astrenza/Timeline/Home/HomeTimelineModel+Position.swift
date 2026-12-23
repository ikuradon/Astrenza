import Foundation
import TimelineSources

// MARK: - The reading position

extension HomeTimelineModel {
  /// Saves the reading position of the timeline shown now (decision 0002, UX-2), off the main actor: when Home leaves
  /// the screen, when the app leaves the foreground, before a rebuilt or restarted timeline replaces it, and every few
  /// seconds in between (`savePositionWhileShown`). Returns the save that runs.
  @discardableResult
  func savePosition() -> Task<Void, Never>? {
    guard let feed = shown?.feed, let position = source?.savedPosition else { return nil }
    return Task { await feed.save(position) }
  }

  /// Another timeline takes this one's place in the Home tab: its place is saved, and what it still reads ends, so the
  /// save never waits for a long read. Returns the save.
  func leave() -> Task<Void, Never>? {
    let save = savePosition()
    if let feed = shown?.feed { Task { await feed.leave() } }
    return save
  }

  /// `savePosition()`, returning once it is saved.
  func savePositionNow() async {
    guard let feed = shown?.feed, let position = source?.savedPosition else { return }
    waitsForSave = true
    defer { waitsForSave = false }
    await feed.save(position)
  }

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
