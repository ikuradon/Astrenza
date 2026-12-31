import QuartzCore
import TimelineSources

/// The app's frames: a display link on the main run loop in its common modes (so frames keep coming while the list
/// tracks a finger), at up to 120 Hz, which ticks with each frame's timestamp; at some ten a second while it rests.
@MainActor
final class DisplayLinkFrameDriver: TimelineFrameDriver {
  private static let full = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
  private static let resting = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)

  private var link: CADisplayLink?
  private var target: DisplayLinkTarget?

  var isResting = false {
    didSet {
      guard isResting != oldValue, let target else { return }
      if isResting {
        link?.preferredFrameRateRange = Self.resting
      } else {
        // A new link: the old one may have its next frame a tenth of a second away.
        run(target)
      }
    }
  }

  /// The time base of the display link's timestamps.
  nonisolated static func now() -> Double { CACurrentMediaTime() }

  func start(_ tick: @escaping @MainActor (Double) -> Void) {
    guard link == nil else { return }
    let target = DisplayLinkTarget { link in tick(link.timestamp) }
    self.target = target
    run(target)
  }

  private func run(_ target: DisplayLinkTarget) {
    link?.invalidate()
    let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.step(_:)))
    link.preferredFrameRateRange = isResting ? Self.resting : Self.full
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
    target = nil
    isResting = false
  }
}
