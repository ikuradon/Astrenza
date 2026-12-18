import UIKit

/// Records the list's pan gesture recognizer: when it began (the finger y at that moment), and the
/// velocity at its end with the time its end was handled (`CACurrentMediaTime()`). A target-action observer
/// only; it never changes the recognizer.
@MainActor
final class PanGestureRecorder: NSObject {
  var onBegan: ((CGFloat) -> Void)?
  var onEnded: ((_ velocity: CGFloat, _ time: Double) -> Void)?
  private weak var recognizer: UIPanGestureRecognizer?
  private weak var window: UIWindow?

  func attach(to recognizer: UIPanGestureRecognizer?, window: UIWindow?) {
    guard recognizer !== self.recognizer else { return }
    detach()
    self.recognizer = recognizer
    self.window = window
    recognizer?.addTarget(self, action: #selector(handle(_:)))
  }

  func detach() {
    recognizer?.removeTarget(self, action: #selector(handle(_:)))
    recognizer = nil
  }

  @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
    let time = CACurrentMediaTime()
    switch recognizer.state {
    case .began: onBegan?(recognizer.location(in: window).y)
    case .ended, .cancelled: onEnded?(recognizer.velocity(in: window).y, time)
    default: break
    }
  }
}
