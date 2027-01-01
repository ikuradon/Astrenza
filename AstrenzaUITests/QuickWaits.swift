import XCTest

/// XCTest's own waits look for the first time after a whole second, also for what is there already: that was more than a
/// quarter of the time of all screen tests. These have the same names, so in this target they take their place, and look
/// at once.
extension XCUIElement {
  @MainActor
  func waitForExistence(timeout: TimeInterval) -> Bool { looks(for: timeout) { exists } }

  @MainActor
  func waitForNonExistence(timeout: TimeInterval) -> Bool { looks(for: timeout) { !exists } }

  /// For what an element becomes: a switch that is on, a button that stands still.
  @MainActor
  func looks(for timeout: TimeInterval, _ isSo: () -> Bool) -> Bool {
    if isSo() { return true }
    let end = Date(timeIntervalSinceNow: timeout)
    // Each look is work for the process that owns the element. The home screen of a phone that was just started did
    // nothing else when it was asked ten times a second, and no notification came for as long as the test waited.
    var pause = 0.1
    while Date.now < end {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: pause))
      pause = min(pause * 1.5, 1)
      guard isSo() else { continue }
      // What came meanwhile may still move. A tap waits for the end of that, but reading a frame does not.
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
      return true
    }
    return false
  }
}
