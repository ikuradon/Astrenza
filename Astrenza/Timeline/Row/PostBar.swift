import SwiftUI
import UIKit

/// The six places of the buttons under a post, spread evenly from the text's left edge to its right one (docs/spec.md,
/// "A post in a list"). They follow from the width alone, so each button stands at the same place on every post of a
/// list, whoever wrote it and whichever buttons it has: a button that is missing leaves its place empty.
enum PostBarPlace: Int, CaseIterable {
  case reply, repost, react, zap, share, more

  /// The box a symbol is centred in, the first one's at the text's left edge and the last one's at its right edge.
  static let symbolSize: CGFloat = 20

  static func step(in width: CGFloat) -> CGFloat { max(0, (width - symbolSize) / CGFloat(allCases.count - 1)) }

  func centre(in width: CGFloat) -> CGFloat { Self.symbolSize / 2 + CGFloat(rawValue) * Self.step(in: width) }

  /// The place whose button takes a touch here. Those at the ends reach half a step out over the row's margin.
  static func at(_ x: CGFloat, in width: CGFloat) -> PostBarPlace? {
    let step = step(in: width)
    guard step > 0 else { return nil }
    return PostBarPlace(rawValue: Int(((x - symbolSize / 2) / step).rounded()))
  }
}

/// Lays out one view for each place, as wide as the way to the next one.
struct PostBarLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    proposal.replacingUnspecifiedDimensions(by: CGSize(width: 264, height: 34))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    let size = ProposedViewSize(width: PostBarPlace.step(in: bounds.width), height: bounds.height)
    for (place, subview) in zip(PostBarPlace.allCases, subviews) {
      let point = CGPoint(x: bounds.minX + place.centre(in: bounds.width), y: bounds.midY)
      subview.place(at: point, anchor: .center, proposal: size)
    }
  }
}

/// Where a post's buttons are, for UIKit (decision 0008): the menu button opens a `UIMenu` there, and a timeline finds
/// the button under a long press. The view behind it takes no touch and has no recognizer.
@MainActor
final class PostBarAnchor {
  fileprivate(set) weak var view: PostBarAnchorView?

  func open(_ menu: UIMenu) { view?.open(menu) }
}

struct PostBarAnchorArea: UIViewRepresentable {
  let anchor: PostBarAnchor

  func makeUIView(context: Context) -> PostBarAnchorView { PostBarAnchorView() }

  func updateUIView(_ view: PostBarAnchorView, context: Context) { anchor.view = view }
}

final class PostBarAnchorView: UIView {
  /// Made at the first tap: only its menu is wanted, and a control in every row would hold the list's pan back.
  private var button: UIButton?

  override init(frame: CGRect) {
    super.init(frame: frame)
    accessibilityElementsHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

  /// Opens the menu at the last place, as a tap on a button with a menu does.
  fileprivate func open(_ menu: UIMenu) {
    let button = button ?? UIButton(type: .custom)
    self.button = button
    if button.superview == nil { addSubview(button) }
    button.frame = symbolFrame(of: .more).insetBy(dx: -12, dy: -7)
    button.menu = menu
    button.showsMenuAsPrimaryAction = true
    button.performPrimaryAction()
  }

  func symbolFrame(of place: PostBarPlace) -> CGRect {
    let size = PostBarPlace.symbolSize
    return CGRect(
      x: place.centre(in: bounds.width) - size / 2, y: (bounds.height - size) / 2, width: size, height: size)
  }

  /// The place a touch is on; nil above and below the buttons.
  func place(at point: CGPoint) -> PostBarPlace? {
    guard (0...bounds.height).contains(point.y) else { return nil }
    return PostBarPlace.at(point.x, in: bounds.width)
  }

  /// The buttons a cell shows.
  static func find(in view: UIView) -> PostBarAnchorView? {
    if let found = view as? PostBarAnchorView { return found }
    return view.subviews.lazy.compactMap(find).first
  }
}
