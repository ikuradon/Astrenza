import TimelineSpikeKit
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
  /// the reservation's reference in place (checked against those rows, `referenceShowingAPost`), as UIKit will hold
  /// it, is past the end the rows allow, the end space grows to cover it (`endSpace(reaching:)`).
  /// `report`: tell UIKit now (no height commit and no batch update follows that would).
  func reserveEndSpace(_ reservation: EndReservation?, report: Bool) {
    guard mutant != .endShrinkClamped, let reservation else { return }
    let reference = referenceShowingAPost(reservation.reference)
    guard let index = indexByID[reference.id] else { return }
    let target = layout.top(of: index) - reference.offset - barInsets.top - reservation.overscroll
    let space = endSpace(reaching: target)
    guard space > layout.endSpace else { return }
    log("endSpace", delta: space - layout.endSpace)
    layout.setEndSpace(space)
    if report { layout.commitContentSize() }
  }

  /// The reference a change keeps, checked against the rows as they stand after it: when keeping `reference` in place
  /// would leave every post ending at or above the ruler, the end space would hold a screen with no post on it. Then the
  /// last post takes the ruler instead, as the removed-anchor rule places a survivor, and the rows below it follow.
  /// That happens when a post kept at the end shrinks: the survivor above removed rows, whose picture learns its size in
  /// the batch that removes them, or in a later one, and when a post kept less than a pixel below the ruler lands at it
  /// on the pixel grid (`placedOffset(ofRow:at:)`): a change of the bars' inset, a relaunch with another inset. Not
  /// decided from the rows before the change, as the removed-anchor rule is: a height the change measures can take the
  /// survivor off screen. Every other placement stays exact. "At or above" allows the picker's tolerance. The
  /// `endShowsNoPost` and `restoreOffScreen` mutants and the removed-anchor mutants keep `reference`: the last model the
  /// container without one case of that rule, which this check would put right. The `endCheckUnaligned` and
  /// `placementUnaligned` mutants judge the requested offset.
  func referenceShowingAPost(_ reference: Reference) -> Reference {
    guard !keepsAPlacementShowingNoPost, let index = indexByID[reference.id], index < layout.count,
      let last = (0..<min(ids.count, layout.count)).last(where: isPost)
    else { return reference }
    let unaligned = mutant == .endCheckUnaligned || mutant == .placementUnaligned
    let offset = unaligned ? reference.offset : placedOffset(ofRow: index, at: reference.offset)
    let bottom = layout.top(of: last + 1) - layout.top(of: index) + offset
    guard bottom <= CGFloat(ProbeViewport.visibilityTolerance) else { return reference }
    return Reference(id: ids[last], offset: 0)
  }

  /// Where row `index` shows, as its top's offset from the ruler, when the list keeps it `offset` from the ruler: UIKit
  /// holds the content offset on the device's pixel grid (it rounds the offset it is given, as `endSpace(reaching:)`
  /// expects), while the ruler is the bars' inset below it, which need not be on that grid. So the row lands up to half a
  /// pixel from `offset`, and a post kept less than half a pixel below the ruler's end can land at it: visibility is
  /// judged here. Not by a larger tolerance: it would reject a placement that shows on the grid it lands on.
  func placedOffset(ofRow index: Int, at offset: CGFloat) -> CGFloat {
    guard let heightCache else { return offset }
    let top = layout.top(of: index)
    return top - heightCache.nearestPixel(top - offset - barInsets.top) - barInsets.top
  }

  private var keepsAPlacementShowingNoPost: Bool {
    switch mutant {
    case .endShowsNoPost, .restoreOffScreen, .survivorAboveScreen, .closingRowAboveScreen, .closingRowInBand,
      .postBelowAboveScreen:
      true
    default: false
    }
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
    let needed = y > maximumOffsetY(contentHeight: layout.top(of: layout.count)) ? endSpace(reaching: y) : 0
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

  /// The end space that lets the offset reach `y`: none unless the offset as UIKit will hold it is past the end the
  /// rows allow, as the trim decides. Not the shortfall alone: in a list shorter than the screen the screen always
  /// reaches below the last row, yet the top of the list is an offset the rows allow and needs no space. Then the
  /// shortfall, rounded up to whole device pixels as a row's height is (`RowHeightCache.aligned`), so the content ends on
  /// the pixel grid and an offset on the grid that needs the space is the content's end. Not a margin above the
  /// shortfall: UIKit holds every offset on the pixel grid (it rounds what it is given), so an end off the grid leaves
  /// the offset a fraction inside it, where a list resting past its end never returns exactly. The end reaches the
  /// offset as UIKit holds it too, since the rows' sum carries float noise that can leave it a rounding error short of
  /// that offset; the space grows by that error, not by a pixel.
  private func endSpace(reaching y: CGFloat) -> CGFloat {
    let rows = layout.top(of: layout.count)
    let held = heightCache.map { max(y, $0.nearestPixel(y)) } ?? y
    let shortfall = shortfall(at: y)
    guard held > maximumOffsetY(contentHeight: rows), shortfall > 0 else { return 0 }
    guard let heightCache else { return shortfall }
    var space = heightCache.aligned(shortfall)
    let short = held - maximumOffsetY(contentHeight: rows + space)
    if short > 0 { space += short }
    // The sum `rows + space` rounds too: a few of its ulps more at most (the space's own are far finer).
    var ulps = 0
    while maximumOffsetY(contentHeight: rows + space) < held && ulps < 8 {
      space += (rows + space).ulp
      ulps += 1
    }
    return space
  }
}
