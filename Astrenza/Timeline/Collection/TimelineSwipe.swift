import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// The swipes on a post (docs/spec.md, W10), a short and a long one to each side, and what the user chose for them
/// (`SwipeChoices`). The row follows the finger, a sign beside it says what lifting it will do, and it returns by itself.
///
/// One pan recognizer of its own beside the list's (decision 0008). It begins only for a movement that is clearly
/// sideways, and nothing waits for it: no failure requirement, so the list's own pan begins as if it were not there, and
/// whichever of the two begins first ends the other. What begins at the very edge of the list opens the fan of the button
/// for a new post instead, if the user wants that (`opensFan`). The row moves by a transform of what its cell draws, never
/// by its frame: the layout, the anchor and the heights know nothing of it (TL-1).
@MainActor
final class TimelineSwipe: NSObject, UIGestureRecognizerDelegate {
  /// The row under the finger, from the swipe's begin to its end.
  private struct Swiped {
    let row: TimelineRowID
    let menu: PostMenu
    /// What this post offers of what was chosen.
    let choices: SwipeChoices
    let cell: UICollectionViewCell
    let sign: UIImageView
    var action: SwipeAction?
  }

  private weak var list: CollectionTimelineController?
  private var swiped: Swiped?
  /// The movement that begins belongs to the fan of the button for a new post and to no row.
  private var leadsFan = false
  private let feedback = UISelectionFeedbackGenerator()

  init(list: CollectionTimelineController, in view: UICollectionView) {
    self.list = list
    super.init()
    let pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
    pan.maximumNumberOfTouches = 1
    pan.delegate = self
    view.addGestureRecognizer(pan)
  }

  func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
    guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view as? UICollectionView, let list
    else { return false }
    leadsFan = opensFan(pan, in: view, of: list)
    guard !leadsFan else {
      let speed = pan.velocity(in: view)
      return -speed.x > 2 * abs(speed.y)
    }
    guard let index = view.indexPathForItem(at: pan.location(in: view)), list.menu(of: list.ids[index.item]) != nil
    else { return false }
    // Not in a post's detail (docs/spec.md, "Writing").
    if case .thread = list.source.row(list.ids[index.item])?.content { return false }
    let speed = pan.velocity(in: view)
    guard abs(speed.x) > 2 * abs(speed.y) else { return false }
    // Also towards a side with nothing on it: the button under the finger would take the movement for a tap.
    return speed.x < 0 || !isPushed(list)
  }

  /// It began in the strip at the right edge, and the user wants the fan there (docs/spec.md, "The compose button"). No
  /// row is swiped from there then. The recognizer knows it when it is asked, so nothing waits here either.
  private func opensFan(_ pan: UIPanGestureRecognizer, in view: UIView, of list: CollectionTimelineController) -> Bool {
    guard AppPreferences.shared.composesFromEdge, list.writer?.composeWays.isEmpty == false else { return false }
    let (finger, way) = (pan.location(in: nil), pan.translation(in: nil))
    return Self.isInStrip(
      CGPoint(x: finger.x - way.x, y: finger.y - way.y), of: view.convert(view.bounds, to: nil))
  }

  /// The outermost 20 points of the list, in its lower half, where the thumb comes in.
  static func isInStrip(_ point: CGPoint, of list: CGRect) -> Bool {
    point.x >= list.maxX - 20 && point.y >= list.midY
  }

  private func moveFan(_ pan: UIPanGestureRecognizer) {
    guard let writer = list?.writer else { return }
    let finger = pan.location(in: nil)
    switch pan.state {
    case .began: writer.fan.open(writer.composeWays, atRightEdgeBeside: finger)
    case .changed: writer.fan.moved(to: finger)
    case .ended: if let way = writer.fan.letGo() { writer.compose(by: way) }
    default: writer.fan.close()
    }
  }

  /// On a pushed screen a movement to the right goes back, as everywhere in iOS.
  private func isPushed(_ list: CollectionTimelineController) -> Bool {
    (list.navigationController?.viewControllers.count ?? 1) > 1
  }

  private func choices(for menu: PostMenu) -> SwipeChoices {
    var choices = AppPreferences.shared.swipes.filter { menu.offers($0) }
    if let list, isPushed(list) { (choices[.shortRight], choices[.longRight]) = (nil, nil) }
    return choices
  }

  @objc func moved(_ pan: UIPanGestureRecognizer) {
    guard !leadsFan else { return moveFan(pan) }
    guard let view = pan.view as? UICollectionView else { return }
    switch pan.state {
    case .began: begin(pan, in: view)
    case .changed: follow(pan.translation(in: view).x, in: view)
    // Where the finger rested, the row may have left meanwhile.
    case .ended: end(performs: swiped.map { isShown($0, in: view) } ?? false)
    default: end(performs: false)
    }
  }

  private func begin(_ pan: UIPanGestureRecognizer, in view: UICollectionView) {
    end(performs: false)
    guard let list, let index = view.indexPathForItem(at: pan.location(in: view)),
      let cell = view.cellForItem(at: index),
      let menu = list.menu(of: list.ids[index.item])
    else { return }
    let sign = UIImageView()
    sign.contentMode = .center
    sign.isAccessibilityElement = false
    cell.insertSubview(sign, belowSubview: cell.contentView)
    swiped = Swiped(row: list.ids[index.item], menu: menu, choices: choices(for: menu), cell: cell, sign: sign)
    feedback.prepare()
  }

  private func follow(_ x: CGFloat, in view: UICollectionView) {
    guard var swiped else { return }
    guard isShown(swiped, in: view) else { return end(performs: false) }
    let offset = swiped.choices.nearest(towards: x) == nil ? 0 : x
    swiped.cell.contentView.layer.sublayerTransform = CATransform3DMakeTranslation(offset, 0, 0)
    let action = swiped.choices.action(movedBy: offset)
    if action != swiped.action, action != nil, AppPreferences.shared.haptics != .none { feedback.selectionChanged() }
    swiped.action = action
    show(swiped, movedBy: offset)
    self.swiped = swiped
  }

  /// False: the row left the list, or its cell draws another one by now, and the swipe is over.
  private func isShown(_ swiped: Swiped, in view: UICollectionView) -> Bool {
    guard let list, let index = view.indexPath(for: swiped.cell), list.ids.indices.contains(index.item) else {
      return false
    }
    return list.ids[index.item] == swiped.row
  }

  /// The list takes the cell off the screen, to draw another row with it.
  func cellLeft(_ cell: UICollectionViewCell) {
    if swiped?.cell === cell { end(performs: false) }
  }

  /// The sign stands in the room the row left, grey until lifting the finger does something.
  private func show(_ swiped: Swiped, movedBy offset: CGFloat) {
    let sign = swiped.sign
    let next = swiped.action ?? swiped.choices.nearest(towards: offset)
    sign.image = next.flatMap { UIImage(systemName: $0.symbol) }
    sign.tintColor = swiped.action.map(\.color) ?? .tertiaryLabel
    let bounds = swiped.cell.bounds
    let width: CGFloat = 64
    // In the middle of what can be seen of the row: a tall one reaches beyond the screen.
    let visible = swiped.cell.superview.map { bounds.intersection(swiped.cell.convert($0.bounds, from: $0)) } ?? bounds
    sign.frame = CGRect(
      x: offset > 0 ? 0 : bounds.maxX - width, y: visible.midY - 22, width: width, height: 44)
  }

  private func end(performs: Bool) {
    guard let swiped else { return }
    self.swiped = nil
    let layer = swiped.cell.contentView.layer
    let from = layer.sublayerTransform
    layer.sublayerTransform = CATransform3DIdentity
    let back = CABasicAnimation(keyPath: "sublayerTransform")
    back.fromValue = from
    back.duration = 0.25
    back.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(back, forKey: "swipe")
    UIView.animate(withDuration: 0.2) {
      swiped.sign.alpha = 0
    } completion: { _ in
      swiped.sign.removeFromSuperview()
    }
    if performs, let action = swiped.action { swiped.menu.perform(action) }
  }
}
