import QuartzCore
import SwiftUI
import UIKit

/// A picture of a list is on its way: a short thin line at the bottom of its box that grows lighter and darker
/// (docs/spec.md, "While something loads"). It lies in the box and gives it no size.
struct LoadingLine: View {
  /// On the picture's blurred colours; else on the grey of an empty box.
  let isOnPicture: Bool

  var body: some View {
    Drawing(isOnPicture: isOnPicture)
      .frame(width: 44, height: 3)
      .padding(10)
      .allowsHitTesting(false)
      // The box says that a picture is here.
      .accessibilityHidden(true)
  }

  private struct Drawing: UIViewRepresentable {
    let isOnPicture: Bool

    func makeUIView(context: Context) -> LoadingLineView { LoadingLineView() }

    func updateUIView(_ view: LoadingLineView, context: Context) {
      view.backgroundColor = isOnPicture ? .white : .secondaryLabel
    }
  }
}

final class LoadingLineView: MovingView {
  init() {
    super.init(frame: .zero)
    layer.cornerRadius = 1.5
    layer.opacity = 0.18
  }

  // Nothing in it moves, so it is the same with "Reduce Motion".
  override func start(isStill: Bool) { Self.breathe(layer, from: 0.18, to: 0.75, lasting: 2) }

  override func stop() { layer.removeAllAnimations() }
}
