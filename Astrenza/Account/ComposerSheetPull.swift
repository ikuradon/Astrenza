import SwiftUI
import UIKit

/// A pull anywhere on the sheet: one that moves it between its heights goes before the system's own, which knows only
/// closing. With `close` it is one that closes: the system moves the sheet then, and this only looks how it ends, as the
/// system would put the keyboard away and leave the sheet open.
struct ComposerSheetPull: UIGestureRecognizerRepresentable {
  let sheet: ComposerSheet
  var close: (() -> Void)?

  @MainActor
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    let sheet: ComposerSheet
    let isClosing: Bool
    private weak var touched: UIView?

    init(sheet: ComposerSheet, isClosing: Bool) { (self.sheet, self.isClosing) = (sheet, isClosing) }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      touched = touch.view
      return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
      let speed = pan.velocity(in: nil)
      guard abs(speed.y) > abs(speed.x), !isForText(pan, down: speed.y > 0) else { return false }
      return sheet.pull(down: speed.y > 0) == (isClosing ? .closes : .moves)
    }

    /// A text longer than its room scrolls until its beginning is there, and a finger on the cursor or on what is
    /// selected moves that.
    private func isForText(_ pan: UIPanGestureRecognizer, down: Bool) -> Bool {
      var view = touched
      while let next = view, !(next is UITextView) { view = next.superview }
      guard let text = view as? UITextView else { return false }
      if text.isFirstResponder {
        guard let range = text.selectedTextRange, range.isEmpty else { return true }
        let translation = pan.translation(in: text)
        let place = pan.location(in: text).applying(.init(translationX: -translation.x, y: -translation.y))
        if text.hasText, text.caretRect(for: range.start).insetBy(dx: -22, dy: -11).contains(place) { return true }
      }
      guard text.contentSize.height > text.bounds.height + 1 else { return false }
      return !down || text.contentOffset.y > 1 - text.adjustedContentInset.top
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
      !isClosing && other is UIPanGestureRecognizer && !(other.delegate is Coordinator)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { isClosing }
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    Coordinator(sheet: sheet, isClosing: close != nil)
  }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.delegate = context.coordinator
    pan.maximumNumberOfTouches = 1
    return pan
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    let (way, speed) = (recognizer.translation(in: nil).y, recognizer.velocity(in: nil).y)
    if let close {
      if recognizer.state == .ended, speed > 500 || way > 80 && speed > -50 { close() }
      return
    }
    switch recognizer.state {
    case .changed: sheet.pulled(by: way)
    case .ended, .cancelled, .failed: sheet.letGo(speed: recognizer.state == .ended ? speed : 0)
    default: break
    }
  }
}
