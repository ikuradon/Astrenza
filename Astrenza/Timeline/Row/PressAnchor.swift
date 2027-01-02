import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import UIKit

/// What in a row has a long press of its own beside the buttons under a post (docs/spec.md, "Long press").
enum PressedPart: Hashable {
  /// Somebody's picture.
  case person(PressedPerson)
  /// A link card, by its address.
  case link(String)
  case picture(PressedPicture)

  /// Half the side of the smallest place that takes the finger.
  fileprivate static let reach: CGFloat = 18
}

/// Somebody as the row under the finger shows them.
struct PressedPerson: Hashable {
  let key: PublicKey
  let profile: HomeProfile?
  /// What their server said of their address, as far as the row knows.
  var verdict: NIP05Verdict?
}

/// Where a part of a row is, for UIKit: a timeline finds what is under a long press by it (decision 0008). The view
/// behind the part takes no touch and has no recognizer.
struct PressAnchor: UIViewRepresentable {
  let part: PressedPart

  func makeUIView(context: Context) -> PressAnchorView { PressAnchorView() }

  func updateUIView(_ view: PressAnchorView, context: Context) { view.part = part }
}

extension View {
  /// Gives this part of a row a long press of its own in the timelines.
  func pressed(_ part: PressedPart) -> some View { background { PressAnchor(part: part) } }
}

final class PressAnchorView: UIView {
  fileprivate(set) var part: PressedPart?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// The part of a cell at `point`, or else a small one whose place reaches there.
  static func find(at point: CGPoint, in view: UIView) -> PressAnchorView? {
    let parts = all(in: view)
    func place(of part: PressAnchorView) -> CGRect { part.convert(part.bounds, to: view) }
    if let part = parts.first(where: { place(of: $0).contains(point) }) { return part }
    return parts.first { part in
      let place = place(of: part)
      let reach = PressedPart.reach
      return place.insetBy(dx: min(0, place.width / 2 - reach), dy: min(0, place.height / 2 - reach)).contains(point)
    }
  }

  private static func all(in view: UIView) -> [PressAnchorView] {
    if let found = view as? PressAnchorView { return [found] }
    return view.subviews.flatMap(all)
  }
}
