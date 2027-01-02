import AstrenzaDesign
import SwiftUI
import UIKit

/// How a web page goes when its button closes it (docs/spec.md, "Links"; decision 0015): back into the card it was opened
/// from, as a picture does, and without that card in sight a little smaller and out. It is the page's own view that
/// flies, in the page's window: nothing below is laid out.
@MainActor
enum PageFlight {
  /// `card`: where it flies to, in the window. `isStill`: with Reduce Motion it only fades.
  static func fly(
    _ page: UIView, to card: CGRect?, isStill: Bool = UIAccessibility.isReduceMotionEnabled,
    then land: @escaping @MainActor () -> Void
  ) {
    // The page takes no tap any more, and its window takes them all: a second one on the button would else be one on what
    // lies under it, which in Home is the accounts' menu.
    page.isUserInteractionEnabled = false
    if isStill {
      UIView.animate(withDuration: Motion.fade.seconds) {
        page.alpha = 0
      } completion: { _ in
        land()
      }
    } else if let card {
      // The card's line goes round it, or else a white page over a white list would have no edge.
      let (mask, edge) = (UIView(frame: page.bounds), UIView(frame: page.bounds))
      mask.backgroundColor = .black
      edge.layer.borderColor = UIColor(Color.border).cgColor
      for shape in [mask, edge] { shape.layer.cornerCurve = .continuous }
      page.addSubview(edge)
      page.mask = mask
      UIView.animate(springDuration: 0.3, bounce: 0) {
        let (held, scale) = page.stand(in: card, showing: page.bounds)
        for shape in [mask, edge] { (shape.frame, shape.layer.cornerRadius) = (held, Corner.card / scale) }
        edge.layer.borderWidth = 1 / scale
      }
      // It melts into the card on the second half of the way. The spring has a long end that nobody sees.
      UIView.animate(withDuration: 0.15, delay: 0.15) {
        page.alpha = 0
      } completion: { _ in
        land()
      }
    } else {
      UIView.animate(withDuration: 0.25) {
        page.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        page.alpha = 0
      } completion: { _ in
        land()
      }
    }
  }
}

extension UIView {
  /// Makes a view as large as the screen as small as a list's box shows it: the middle of `shown`, a part of it, fills
  /// `box`. Gives back what of the view the box holds, for a mask, and by how much the view is smaller.
  func stand(in box: CGRect, showing shown: CGRect) -> (held: CGRect, scale: CGFloat) {
    let scale = max(box.width / shown.width, box.height / shown.height)
    transform = CGAffineTransform(
      translationX: box.midX - bounds.midX - scale * (shown.midX - bounds.midX),
      y: box.midY - bounds.midY - scale * (shown.midY - bounds.midY)
    ).scaledBy(x: scale, y: scale)
    let size = CGSize(width: box.width / scale, height: box.height / scale)
    let held = CGRect(
      x: shown.midX - size.width / 2, y: shown.midY - size.height / 2, width: size.width, height: size.height)
    return (held, scale)
  }
}
