import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// The swipes on a post (docs/spec.md, W10): right to reply, left to repost, further left to open the conversation. The
/// row follows the finger, a sign beside it says what lifting it will do, and it returns by itself.
///
/// One pan recognizer of its own beside the list's (decision 0008). It begins only for a movement that is clearly
/// sideways, and nothing waits for it: no failure requirement, so the list's own pan begins as if it were not there, and
/// whichever of the two begins first ends the other. The row moves by a transform of what its cell draws, never by its
/// frame: the layout, the anchor and the heights know nothing of it (TL-1).
@MainActor
final class TimelineSwipe: NSObject, UIGestureRecognizerDelegate {
  enum Action: Equatable {
    case reply
    case repost
    case open

    /// What lifting the finger does after a movement of `x` points.
    init?(movedBy x: CGFloat) {
      switch x {
      case 64...: self = .reply
      case ...(-168): self = .open
      case ...(-64): self = .repost
      default: return nil
      }
    }

    var symbol: String {
      switch self {
      case .reply: "arrowshape.turn.up.left.fill"
      case .repost: "arrow.2.squarepath"
      case .open: "text.bubble.fill"
      }
    }

    var color: UIColor {
      switch self {
      case .reply: .systemBlue
      case .repost: .systemGreen
      case .open: .systemIndigo
      }
    }
  }

  /// The row under the finger, from the swipe's begin to its end.
  private struct Swiped {
    let row: TimelineRowID
    let post: EventID
    let cell: UICollectionViewCell
    let sign: UIImageView
    var action: Action?
  }

  private weak var list: CollectionTimelineController?
  private var swiped: Swiped?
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
    guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view as? UICollectionView, let list,
      list.writer != nil, let index = view.indexPathForItem(at: pan.location(in: view)),
      list.drawnPost(list.ids[index.item]) != nil
    else { return false }
    // Not in a post's detail (docs/spec.md, "Writing").
    if case .thread = list.source.row(list.ids[index.item])?.content { return false }
    let speed = pan.velocity(in: view)
    guard abs(speed.x) > 2 * abs(speed.y) else { return false }
    // On a pushed screen a movement to the right goes back, as everywhere in iOS.
    return speed.x < 0 || (list.navigationController?.viewControllers.count ?? 1) <= 1
  }

  @objc private func moved(_ pan: UIPanGestureRecognizer) {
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
      let post = list.drawnPost(list.ids[index.item])
    else { return }
    let sign = UIImageView()
    sign.contentMode = .center
    sign.isAccessibilityElement = false
    cell.insertSubview(sign, belowSubview: cell.contentView)
    swiped = Swiped(row: list.ids[index.item], post: post.id, cell: cell, sign: sign)
    feedback.prepare()
  }

  private func follow(_ x: CGFloat, in view: UICollectionView) {
    guard var swiped, let list else { return }
    guard isShown(swiped, in: view) else { return end(performs: false) }
    let toTheRight = x > 0 && (list.navigationController?.viewControllers.count ?? 1) <= 1
    let offset = x < 0 || toTheRight ? x : 0
    swiped.cell.contentView.layer.sublayerTransform = CATransform3DMakeTranslation(offset, 0, 0)
    let action = Action(movedBy: offset)
    if action != swiped.action, action != nil { feedback.selectionChanged() }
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
    let next = swiped.action ?? (offset > 0 ? .reply : .repost)
    sign.image = UIImage(systemName: next.symbol)
    sign.tintColor = swiped.action == nil ? .tertiaryLabel : next.color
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
    guard performs, let action = swiped.action, let list, let writer = list.writer else { return }
    switch action {
    case .reply: writer.compose(at: .reply(to: swiped.post))
    case .repost: if writer.canWrite { writer.reposting = swiped.post } else { writer.problem = .readOnly }
    case .open: list.openNote.handler(swiped.post)
    }
  }
}
