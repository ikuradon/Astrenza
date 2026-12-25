import UIKit

/// How the viewer comes and goes: the picture flies out of its box in the list and back into it, which is empty
/// meanwhile. Without a box to go to (a picture under "+N", or the row is gone), and with Reduce Motion, it fades.
extension ViewerStageView {
  func enter() {
    guard let page, let shown = page.shown, let box else {
      alpha = 0
      return UIView.animate(withDuration: 0.2) { self.alpha = 1 }
    }
    backdrop.alpha = 0
    page.put(into: box, shown: shown, radius: radius)
    UIView.animate(springDuration: 0.35, bounce: 0, options: .allowUserInteraction) {
      page.transform = .identity
      page.cut(to: shown, radius: 0)
      self.backdrop.alpha = 1
    } completion: { isDone in
      // Not when a finger took it meanwhile.
      if isDone, !self.isHeld { page.makeWhole() }
    }
  }

  /// A drag that was too short.
  func comeBack() {
    guard let page else { return tell(.dragging(nil)) }
    // A page without its picture went with the finger too, but as a whole.
    let shown = page.mask == nil ? nil : page.shown
    UIView.animate(springDuration: 0.35, bounce: 0.15, options: .allowUserInteraction) {
      page.transform = .identity
      if let shown { page.cut(to: shown, radius: 0) }
      self.backdrop.alpha = 1
    } completion: { isDone in
      if isDone, !self.isHeld { page.makeWhole() }
    }
    tell(.dragging(nil))
  }

  func leave() {
    guard !isLeaving else { return }
    isLeaving = true
    stopMoving()
    let left = { [tell] (_: Bool) in tell(.left) }
    guard let page, let shown = page.shown, let box else {
      // The box shows its picture again before the black over it is gone.
      MediaBoxes.shared.giveBack()
      return UIView.animate(withDuration: 0.2, animations: { self.alpha = 0 }, completion: left)
    }
    // An enlarged picture is larger than the screen.
    page.picture?.zoom.clipsToBounds = false
    if page.mask == nil { page.cut(to: shown, radius: 0) }
    UIView.animate(springDuration: 0.3, bounce: 0) {
      page.put(into: box, shown: shown, radius: self.radius)
      self.backdrop.alpha = 0
    } completion: {
      left($0)
    }
  }

  /// What still moves by itself stops where the finger takes it.
  func stopMoving() {
    backdrop.layer.removeAllAnimations()
    page?.layer.removeAllAnimations()
    page?.mask?.layer.removeAllAnimations()
  }

  /// The box of the page's picture in the list, if it is on the screen and the picture may fly.
  private var box: CGRect? {
    guard !UIAccessibility.isReduceMotionEnabled, let box = MediaBoxes.shared.box(of: item) else { return nil }
    let here = convert(box, from: nil)
    return here.intersects(bounds) && !here.isEmpty ? here : nil
  }

  private var radius: CGFloat { item.media.count == 1 ? HomeMediaView.cornerRadius : 0 }
}
