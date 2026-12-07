import UIKit

/// A passive window-level gesture recognizer that only records where the finger is. It never
/// recognizes, never cancels or delays touches, and recognizes simultaneously with everything, so the
/// list's own scrolling is unchanged. Finger y is in window coordinates.
final class FingerObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
  private(set) var fingerY: CGFloat?
  private(set) var isTouching = false
  /// Finger y at the last touch-down, and y and time (`CACurrentMediaTime` base) of the last lift.
  private(set) var touchDownY: CGFloat?
  private(set) var liftTime: Double?
  /// Called when the first finger touches down and when the last finger lifts (harness).
  var onTouchBegan: (() -> Void)?
  var onTouchEnded: (() -> Void)?
  /// The same events with their finger y (probe gesture record).
  var onTouchDown: ((CGFloat) -> Void)?
  var onLift: ((CGFloat, Double) -> Void)?

  private weak var trackedTouch: UITouch?

  init() {
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
    requiresExclusiveTouchType = false
    delegate = self
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard trackedTouch == nil, let touch = touches.first else { return }
    trackedTouch = touch
    fingerY = touch.location(in: nil).y
    touchDownY = fingerY
    isTouching = true
    onTouchBegan?()
    if let fingerY { onTouchDown?(fingerY) }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let trackedTouch, touches.contains(trackedTouch) else { return }
    fingerY = trackedTouch.location(in: nil).y
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    finish(touches)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    finish(touches)
  }

  private func finish(_ touches: Set<UITouch>) {
    guard let touch = trackedTouch, touches.contains(touch) else { return }
    let y = touch.location(in: nil).y
    fingerY = y
    liftTime = touch.timestamp
    trackedTouch = nil
    isTouching = false
    state = .failed
    onLift?(y, touch.timestamp)
    onTouchEnded?()
  }

  override func reset() {
    super.reset()
    trackedTouch = nil
    isTouching = false
  }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool { true }
}
