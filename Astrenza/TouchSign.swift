import SwiftUI
import UIKit

/// Says that a finger came down on the view it lies over, and takes no touch.
struct TouchSign: UIViewRepresentable {
  let touched: (UIEvent?) -> Void

  final class SignView: UIView {
    var touched: (UIEvent?) -> Void = { _ in }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if bounds.contains(point) { touched(event) }
      return nil
    }
  }

  func makeUIView(context: Context) -> SignView { SignView() }
  func updateUIView(_ view: SignView, context: Context) { view.touched = touched }
}
