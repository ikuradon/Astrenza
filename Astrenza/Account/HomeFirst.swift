import Observation
import QuartzCore
import TimelineSources

/// Whether an account that opens still waits for Home (docs/spec.md, "Home"): what Home's first posts do not need would
/// take the store, the processor and the main actor from them. It is over once the posts are on the screen, and as soon
/// as there is nothing to wait for: Home has none, cannot read them, first has to look for people, or is not looked at.
/// No time is set for it: each of these is a state that comes by itself or by the user.
@MainActor @Observable
final class HomeFirst {
  /// Also of an account without tabs, which the entry screen looks up.
  private(set) var isOver = true
  /// Since when Home's posts stand, on the clock of `CACurrentMediaTime`; nil: not yet, or something else came first.
  private(set) var stood: Double?
  /// Only tests read it.
  @ObservationIgnored private(set) var waiting: [AsyncStream<Never>.Continuation] = []
  @ObservationIgnored private let frames = DisplayLinkFrameDriver()

  /// The tabs were made, and Home is the first.
  func begin() { isOver = false }

  /// Home has its rows, with posts or without. `onScreen`: the view makes a list of them and lays it out late in a frame
  /// of the display, after the frame's tick, so the first tick that finds it laid out ends the wait: the frame before
  /// drew it. A display that is off ticks no more, and the app cannot be in front then.
  func listComes(of source: HomeTimelineSource, onScreen: Bool) {
    guard !isOver else { return }
    guard onScreen else { return end() }
    frames.stop()
    frames.start { _ in
      guard Self.isLaidOut(source) else { return }
      if source.rowIDs.contains(where: { source.post($0) != nil }) { self.stood = CACurrentMediaTime() }
      self.end()
    }
  }

  /// From its first layout on the list knows where its rows stand.
  private static func isLaidOut(_ source: HomeTimelineSource) -> Bool {
    guard let list = source.rowPlacement else { return false }
    guard let row = source.rowIDs.first else { return true }
    return list.rulerOffset(of: row) != nil
  }

  func end() {
    frames.stop()
    isOver = true
    for waiter in waiting { waiter.finish() }
    waiting = []
  }

  /// False: the task was cancelled first.
  func wait() async -> Bool {
    if !isOver {
      let (over, waiter) = AsyncStream.makeStream(of: Never.self)
      waiting.append(waiter)
      for await _ in over {}
    }
    return !Task.isCancelled
  }

  /// Does the work then, unless the task is cancelled first.
  func then(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    Task { if await wait() { await work() } }
  }
}
