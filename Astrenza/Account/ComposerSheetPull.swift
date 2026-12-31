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
      guard abs(speed.y) > abs(speed.x), !isForText(down: speed.y > 0) else { return false }
      return sheet.pull(down: speed.y > 0) == (isClosing ? .closes : .moves)
    }

    /// A text longer than its room scrolls until its beginning is there, and a finger on what is selected moves that.
    private func isForText(down: Bool) -> Bool {
      guard let text = Self.nearest(UITextView.self, to: touched) else { return false }
      if text.isFirstResponder, text.selectedTextRange?.isEmpty != true { return true }
      guard text.contentSize.height > text.bounds.height + 1 else { return false }
      return !down || text.contentOffset.y > 1 - text.adjustedContentInset.top
    }

    private static func nearest<Kind>(_ kind: Kind.Type, to view: UIView?) -> Kind? {
      var view = view
      while let next = view, !(next is Kind) { view = next.superview }
      return view as? Kind
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
      !isClosing && other is UIPanGestureRecognizer && !(other.delegate is Coordinator)
    }

    /// The one that closes looks on beside all others but the long press of a text, which takes the cursor along with the
    /// finger: at once from where the cursor is, and after a rest from anywhere. In an empty text it has nowhere to go.
    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      guard isClosing, other is UILongPressGestureRecognizer else { return isClosing }
      return Self.nearest((any UIKeyInput).self, to: other.view)?.hasText != true
    }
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
