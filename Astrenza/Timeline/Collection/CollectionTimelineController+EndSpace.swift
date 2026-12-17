import UIKit

/// The end of a list (decision 0002, "End of a list"). A change that keeps the post being read in place can leave less
/// content below the screen's top than the screen shows: a row shrinking on screen near the end, or the anchored post
/// and the posts below it removed. UIKit would clamp the offset into the shorter content and every row on screen would
/// move down. So the change adds the shortfall as blank space below the last row (`TimelineStackLayout.endSpace`), in
/// the same layout update, and the offset stays. The space never moves anything when it goes: it shrinks only to the
/// shortfall left at the current offset (as the user scrolls back up, or as content below grows or an older page is
/// appended) and is gone once the rows cover the screen again.
extension CollectionTimelineController {
  /// What the change running in `preservingAnchor` keeps: its reference, and how far the offset already was past the
  /// end the content allowed before the change (a bounce, or a jump past the end). That part is not kept: the end
  /// space keeps only an offset the content allowed.
  struct EndReservation {
    let reference: Reference
    let overscroll: CGFloat
  }

  /// The largest offset UIKit allows with a content of `height` (its clamp).
  func maximumOffsetY(contentHeight height: CGFloat) -> CGFloat {
    guard let collectionView else { return 0 }
    let inset = collectionView.adjustedContentInset
    return max(-inset.top, height + inset.bottom - collectionView.bounds.height)
  }

  /// The reservation for a change about to run against `reference`, from the offset and content now.
  func endReservation(for reference: Reference?) -> EndReservation? {
    guard let reference, let collectionView else { return nil }
    let overscroll = collectionView.contentOffset.y - maximumOffsetY(contentHeight: layout.contentHeight)
    return EndReservation(reference: reference, overscroll: max(0, overscroll))
  }

  /// After a change's heights and rows are in the layout and before UIKit learns of them: when the offset that keeps
  /// the reservation's reference in place is past the end the content allows, the end space grows to cover it.
  /// `report`: tell UIKit now (no height commit and no batch update follows that would).
  func reserveEndSpace(_ reservation: EndReservation?, report: Bool) {
    guard mutant != .endShrinkClamped, let reservation, let index = indexByID[reservation.reference.id] else {
      return
    }
    let target = layout.top(of: index) - reservation.reference.offset - barInsets.top - reservation.overscroll
    guard target > maximumOffsetY(contentHeight: layout.contentHeight) else { return }
    let space = Self.endSpace(covering: shortfall(at: target))
    guard space > layout.endSpace else { return }
    log("endSpace", delta: space - layout.endSpace)
    layout.setEndSpace(space)
    if report { layout.commitContentSize() }
  }

  /// Shrinks the end space to what the current offset still needs, never below it (nothing moves). Not while the list
  /// coasts: the momentum hold keeps every layout change out of a deceleration, since one can make UIKit skip a
  /// deceleration step, and a trim changes UIKit's content size in every frame of a fling back up. What the coast left
  /// goes in the first tick that no longer coasts (`pollMomentum()`: the momentum ended or a touch began).
  func trimEndSpace() {
    guard layout.endSpace > 0, let collectionView, mutant == .endSpaceTrimWhileDecelerating || !isDecelerating else {
      return
    }
    let y = collectionView.contentOffset.y
    let needed =
      y > maximumOffsetY(contentHeight: layout.top(of: layout.count)) ? Self.endSpace(covering: shortfall(at: y)) : 0
    guard needed < layout.endSpace else { return }
    log("endSpace", delta: needed - layout.endSpace)
    layout.setEndSpace(needed)
    layout.commitContentSize()
  }

  /// How far the screen's bottom reaches below the last row at offset `y`.
  private func shortfall(at y: CGFloat) -> CGFloat {
    guard let collectionView else { return 0 }
    return y + collectionView.bounds.height - collectionView.adjustedContentInset.bottom - layout.top(of: layout.count)
  }

  /// `shortfall` rounded up to the next 1/256 pt, always above it: the offset that needs it then lies inside the
  /// content by a fraction of a point, never a rounding error past its end, which UIKit would clamp (a scroll).
  private static func endSpace(covering shortfall: CGFloat) -> CGFloat {
    shortfall > 0 ? ((shortfall * 256).rounded(.down) + 1) / 256 : 0
  }
}
