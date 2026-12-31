import HomeTimeline
import NostrKit
import Testing

@testable import TimelineSources

/// Frames the test delivers itself (`fire(at:)`), as the display link delivers them in the app: a tick with the frame's
/// time, only between `start` and `stop`.
@MainActor
final class ManualFrameDriver: TimelineFrameDriver {
  private var tick: (@MainActor (Double) -> Void)?
  /// The calls the source made, in order.
  private(set) var calls: [String] = []
  var isResting = false

  var isRunning: Bool { tick != nil }

  func start(_ tick: @escaping @MainActor (Double) -> Void) {
    calls.append("start")
    guard self.tick == nil else { return }
    self.tick = tick
  }

  func stop() {
    calls.append("stop")
    tick = nil
  }

  /// One frame at `time`: the source ticks if it runs.
  func fire(at time: Double) {
    tick?(time)
  }
}

extension HomeSourceHost {
  /// A source the test ticks itself (`tick(now:)`, or `fire(at:)` on `frames` once started), whose clock reads `now`,
  /// with no picture ready, and the app's name line height (`TimelineLayoutPolicy.nameLineHeight`).
  static func manual(_ frames: ManualFrameDriver = ManualFrameDriver(), now: Double = 0) -> HomeSourceHost {
    HomeSourceHost(frames: frames, clock: { now }, pictureReady: { _, _ in false }, nameLineHeight: 22)
  }
}

/// The sources the tests build, on a host whose frames never tick by themselves: the tests tick them.
extension HomeTimelineSource {
  convenience init(
    authors: Set<PublicKey>, account: PublicKey? = nil, diagnosticsName: String = "home",
    rowCap: Int = HomeMaterializer.defaultRowCap, mutant: HomeTimelineMutant? = nil
  ) {
    self.init(
      authors: authors, account: account, diagnosticsName: diagnosticsName, rowCap: rowCap, mutant: mutant,
      host: .manual())
  }

  convenience init(
    profile header: ProfileHeader, tab: ProfileListTab, account: PublicKey? = nil, mutant: HomeTimelineMutant? = nil
  ) {
    self.init(profile: header, tab: tab, account: account, mutant: mutant, host: .manual())
  }
}

extension Trait where Self == TimeLimitTrait {
  /// Stops a test that hangs; it never decides a result that ends. Generous, because the limit counts from the start
  /// of the run, waiting for a thread or the main actor included, so a tighter cap fails on runner speed.
  static var hangCap: Self { .timeLimit(.minutes(20)) }
}
