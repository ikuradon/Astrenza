import TimelineSources
import TimelineSpikeKit
import UIKit

/// The list's tap token (decision 0002, "Gap load, Anchoring": the upper-half exception, the one exception to R6): an
/// upper-half tap on a load row whose source accepts its older end creates it; every event after the tap that would make
/// the reader's place differ from the one they tapped in ends it, through `endTapToken(_:)` with its reason. While it
/// holds, the batch that applies the tap's fill alone keeps the tapped row's lower neighbour in place instead of the
/// R6 anchor, so the posts below the row stay and the row and everything above it move up by the posts.
struct CollectionTapToken: Equatable {
  let id: Int
  let rowID: TimelineRowID
  /// Whether a finger was on the list when the token last read it (at the tap, then at each momentum poll): a touch
  /// ends the token only as a change from not tracking to tracking, so the tap's own touch, still read at the next
  /// tick, does not.
  var tracking: Bool
}

/// The last token id handed out, across lists: a rebuilt list's tokens never match a fill its predecessor started.
@MainActor
private enum CollectionTapTokenIDs {
  static var last = 0
}

extension CollectionTimelineController {
  /// A new token for the tap on load row `id` (any earlier one ended with `otherTap` first).
  func beginTapToken(for id: TimelineRowID) -> Int {
    CollectionTapTokenIDs.last += 1
    let token = CollectionTapTokenIDs.last
    tapToken = CollectionTapToken(id: token, rowID: id, tracking: scrollMotion?.tracking ?? false)
    log("tapTokenBegin", rows: [id], detail: "\(token)")
    return token
  }

  /// The one place a tap token ends, with why (`TapTokenEnd`); the source hears it, and its trace with it. The
  /// container's own compensation (other batches, the end space) never calls it. The `tokenSurvives` mutants and the
  /// named exception mutants drop their reasons here.
  func endTapToken(_ reason: TapTokenEnd) {
    guard let token = tapToken, !tapTokenSurvives(reason) else { return }
    tapToken = nil
    log("tapTokenEnd", rows: [token.rowID], detail: reason.rawValue)
    source.tapTokenEnded(token.id, reason: reason)
  }

  private func tapTokenSurvives(_ reason: TapTokenEnd) -> Bool {
    if reason == survivingTapTokenEnd { return true }
    switch mutant {
    case .exceptionAfterTouch: return reason == .touch
    case .exceptionAfterScroll: return reason == .touch || reason == .tracking
    case .exceptionAfterInsetChange: return reason == .foreignOffset
    case .exceptionOnHeldFill: return [.touch, .tracking, .deceleration].contains(reason)
    default: return false
    }
  }

  /// The momentum poll's look at the token: a deceleration ends it, and so does a touch that began since the token last
  /// read the list (a change to tracking); the `ownTouchClearsToken` mutant ends it at any touch read, the tap's own
  /// included.
  func pollTapToken(decelerating: Bool, tracking: Bool) {
    guard let token = tapToken else { return }
    if decelerating { endTapToken(.deceleration) }
    if tracking && (!token.tracking || mutant == .ownTouchClearsToken) { endTapToken(.touch) }
    tapToken?.tracking = tracking
  }

  /// How the list anchors the fill of its live tap token: by the upper-half exception, or by the usual rule with why.
  enum TokenFillAnchoring {
    case exception(Reference)
    case usual(TapTokenUsual)

    /// The row the exception keeps in place.
    var reference: Reference? {
      if case .exception(let reference) = self { return reference }
      return nil
    }

    var usual: TapTokenUsual? {
      if case .usual(let why) = self { return why }
      return nil
    }
  }

  /// The upper-half exception for `batch` (`nil`: not the live token's fill): the reference is the tapped row's lower
  /// neighbour (the nearest row below it that stays: not removed in the batch, nor another row it fills) at its offset, when
  /// 1. the batch is the fill of the live token's tap (it carries the token and the row, from the older end),
  /// 2. nothing ended the token since the tap (`endTapToken(_:)`),
  /// 3. the batch applies that fill and nothing else (the source applies it in a tick of its own, and labels only that
  ///    batch; it declares no height change and carries no scroll request),
  /// 4. the lower neighbour exists and is at least partly on screen (between the ruler and the bottom inset),
  /// 5. unread posts would not lie on both sides of the reader there, which only the source can tell
  ///    (`TimelineSource.unreadOnBothSides(keeping:)`).
  /// Else the usual rule.
  func upperHalfException(_ batch: TimelineApplyBatch) -> TokenFillAnchoring? {
    let unlabelled = mutant == .exceptionOnNewerEnd || mutant == .exceptionOnHeldFill
    guard let token = tapToken, let index = indexByID[token.rowID],
      unlabelled ? batch.filledGaps.contains(token.rowID) : batch.appliesFill(ofToken: token.id)
    else { return nil }
    if !unlabelled {
      guard batch.tapToken == token.id, batch.tapTokenRow == token.rowID, batch.end(of: token.rowID) == .older,
        batch.heightChanges.isEmpty, batch.scrollRequests.isEmpty
      else { return .usual(.otherChanges) }
    }
    let skipped = Set(batch.removedIDs).union(batch.filledGaps).union(batch.insertedIDs)
    var below = index + 1
    while below < ids.count && skipped.contains(ids[below]) { below += 1 }
    guard below < ids.count, mutant == .exceptionNeighbourOffScreen || isPartlyOnScreen(below) else {
      return .usual(.noRowBelow)
    }
    guard !source.unreadOnBothSides(keeping: ids[below]) else { return .usual(.unreadOnBothSides) }
    return .exception(Reference(id: ids[below], offset: layout.top(of: below) - rulerY))
  }

  /// Row `index` shows more than the picker's tolerance of itself between the ruler and the bottom inset.
  private func isPartlyOnScreen(_ index: Int) -> Bool {
    guard let collectionView, index < layout.count else { return false }
    let frame = layout.frame(of: index)
    let ruler = rulerY
    let bottom = ruler + collectionView.bounds.height - barInsets.top - barInsets.bottom
    return min(frame.maxY, bottom) - max(frame.minY, ruler) > CGFloat(ProbeViewport.visibilityTolerance)
  }

  /// The app went to the background: the list left the screen.
  @objc func appDidEnterBackground() {
    endTapToken(.leftScreen)
    endFollowing()
  }

  /// SwiftUI removed the list (its source was rebuilt, or the screen that showed it went away): its token ends with
  /// it, and the source hears why.
  func listDismantled() {
    endTapToken(.rebuild)
  }

  /// The fill of a tap token the batch applies, told to the source's trace with the row the list kept, and why under the
  /// usual rule (`nil`: by the upper-half exception). The token's life ends with its fill, without a reason of
  /// `TapTokenEnd`: nothing the reader did ended it.
  func reportTapTokenFill(_ batch: TimelineApplyBatch, kept: TimelineRowID?, anchoring: TokenFillAnchoring?) {
    guard let token = batch.tapToken ?? batch.sharedTapToken else { return }
    if tapToken?.id == token { tapToken = nil }
    let usual = anchoring == nil ? TapTokenUsual.otherChanges : anchoring?.usual
    log("tapTokenFill", rows: kept.map { [$0] }, detail: usual?.rawValue ?? "exception")
    source.tapTokenFillApplied(token, kept: kept, usual: usual)
  }
}
