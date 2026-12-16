import QuartzCore
import TimelineSources

/// The app's frames: a display link on the main run loop in its common modes (so frames keep coming while the list
/// tracks a finger), at up to 120 Hz, which ticks with each frame's timestamp.
@MainActor
final class DisplayLinkFrameDriver: TimelineFrameDriver {
  private var link: CADisplayLink?
  private var target: DisplayLinkTarget?

  /// The time base of the display link's timestamps.
  nonisolated static func now() -> Double { CACurrentMediaTime() }

  func start(_ tick: @escaping @MainActor (Double) -> Void) {
    guard link == nil else { return }
    let target = DisplayLinkTarget { link in tick(link.timestamp) }
    let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.step(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    self.link = link
    self.target = target
  }

  func stop() {
    link?.invalidate()
    link = nil
    target = nil
  }
}
