import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Anchor bookkeeping, batch apply and measuring ahead of scrolling (restore: `CollectionTimelineController+Restore`).
extension CollectionTimelineController {
  /// A row and its top's offset from the ruler (the top of the visible content), in points.
  struct Reference: Equatable {
    var id: TimelineRowID
    var offset: CGFloat
  }

  /// The ruler in content coordinates: the top of the list's own frame (`barInsets`, set by
  /// `extendUnderBars()`). Not the content inset: the refresh control adds its height to it while it refreshes,
  /// and that inset change must not move the ruler, and so the anchor or the reported reading position
  /// (decision 0002).
  var rulerY: CGFloat {
    guard let collectionView else { return 0 }
    return collectionView.contentOffset.y + barInsets.top
  }

  /// The top anchor from the layout, picked by the shared picker (`AnchorPicker.topAnchor`, rule R6 of
  /// `TimelineAnchor`) over the rows that reach into the visible area, in content coordinates: the row
  /// containing the ruler while more than half of it is visible (of its own height or of the visible area's),
  /// else the next visible row, else the containing row. The picker's tolerance applies: a row whose top sits
  /// on the ruler but a few 1e-10 pt above it in content coordinates is the anchor, not the row below it
  /// (otherwise a growth of that row would be compensated against the next row and move it on screen by the
  /// whole growth); and only a visible row can take over from the containing row (compensating against a row
  /// below the screen would move the only visible row by its own growth).
  func currentReference() -> Reference? {
    guard !ids.isEmpty, layout.count == ids.count, let collectionView else { return nil }
    let ruler = rulerY
    let inset = barInsets
    let bottom = ruler + collectionView.bounds.height - inset.top - inset.bottom
    let tolerance = CGFloat(ProbeViewport.visibilityTolerance)
    // From the row before the one ending below the ruler (a row ending within the tolerance of it) to the
    // first row starting at or below the bottom: every row the picker can choose.
    var index = max(0, layout.firstIndex(endingBelow: ruler - tolerance) - 1)
    var rows: [RowFrame] = []
    while index < layout.count {
      let frame = layout.frame(of: index)
      rows.append(RowFrame(rowID: ids[index], minY: Double(frame.minY), height: Double(frame.height)))
      if frame.minY >= bottom { break }
      index += 1
    }
    guard
      let picked = AnchorPicker.topAnchor(rows: rows, rulerY: Double(ruler), bottomY: Double(bottom)),
      var pickedIndex = indexByID[picked.frame.rowID]
    else { return nil }
    if mutant == .wrongPick { pickedIndex = min(pickedIndex + 2, ids.count - 1) }
    return Reference(id: ids[pickedIndex], offset: layout.top(of: pickedIndex) - ruler)
  }

  /// The reference compensation keeps in place: the restored row at its saved offset while it holds
  /// (`restoredReference`), else the current top anchor.
  func compensationReference() -> Reference? {
    if let restored = restoredReference, indexByID[restored.id] != nil { return restored }
    return currentReference()
  }

  /// The restored reference ends at the first touch or scroll of the list, or when a batch removes its row (`reason` is
  /// logged). The source hears every such end, also once the reference ended: a fallback restore it holds ends only at
  /// the user's touch or scroll, which can come after an inset change or a removal ended the reference.
  func restoredReferenceEnded(_ reason: RestoredReferenceEnd) {
    source.restoredReferenceEnded(reason)
    guard restoredReference != nil else { return }
    restoredReference = nil
    log("restoreReferenceEnd", detail: reason.rawValue)
  }

  /// Performs `change` (heights, rows) and moves the content so `reference` (default:
  /// `compensationReference()`) keeps its offset from the ruler. Runs before the frame is committed. Near the end of the
  /// list the change gets the end space that offset needs before UIKit learns of it (`reserveEndSpace`), and the end
  /// space shrinks to what the offset still needs after it (`trimEndSpace`); where that offset would show no post, the
  /// last post takes the ruler instead (`referenceShowingAPost`).
  /// `mutable`: the probe sensitivity mutants apply to this compensation (store batches and Dynamic
  /// Type changes, not setup work such as restore). `measuresGrowth`: the change measures a row whose height change a
  /// batch declared (only the `growthUncompensated` mutant reads it).
  func preservingAnchor(
    reference explicit: Reference? = nil, mutable: Bool = false, measuresGrowth: Bool = false,
    _ change: () -> Void
  ) {
    let reference = explicit ?? compensationReference()
    let reservation = endReservation(for: reference)
    runningEndReservation = reservation
    change()
    runningEndReservation = nil
    let kept = reference.map(keptShowingAPost)
    reserveEndSpace(reservation, report: !layout.hasPendingHeightChanges)
    var delta: CGFloat = 0
    if let kept, let index = indexByID[kept.id], let collectionView {
      let target = layout.top(of: index) - kept.offset - barInsets.top
      delta = target - collectionView.contentOffset.y
    }
    var mutant = mutable ? mutant?.compensationMutant : nil
    if mutant == .growthUncompensated { mutant = measuresGrowth ? .uncompensated : nil }
    if layout.hasPendingHeightChanges && mutant == nil {
      // Height-only change: the compensation travels with the layout invalidation.
      log("adjust", delta: delta)
      isAdjusting = true
      layout.commitHeightChanges(offsetAdjustment: delta)
      isAdjusting = false
    } else {
      layout.commitHeightChanges(offsetAdjustment: 0)
      compensate(by: delta, mutant: mutant)
    }
    trimEndSpace()
  }

  /// `reference` checked against the rows after a change (`referenceShowingAPost`). A restored reference that moves
  /// stays the restored reference where it now is, so the list holds, and reports as the reading position, the
  /// placement it shows.
  private func keptShowingAPost(_ reference: Reference) -> Reference {
    let kept = referenceShowingAPost(reference)
    guard kept != reference else { return kept }
    log("showsAPost", delta: kept.offset - reference.offset, rows: [kept.id])
    if restoredReference == reference { restoredReference = kept }
    return kept
  }

  /// Shifts `contentOffset` by `delta` (the mutants deliberately get this wrong).
  func compensate(by delta: CGFloat, mutant: CollectionTimelineMutant?) {
    guard delta != 0, let collectionView else { return }
    log("compensate", delta: delta, detail: mutant?.rawValue)
    switch mutant {
    case nil:
      setOffsetY(collectionView.contentOffset.y + delta)
    case .partial:
      setOffsetY(collectionView.contentOffset.y + delta * 0.9)
    case .uncompensated, .growthUncompensated:
      break
    case .late:
      DispatchQueue.main.async { [weak self] in
        guard let self, let collectionView = self.collectionView else { return }
        self.setOffsetY(collectionView.contentOffset.y + delta)
      }
    case .perFrameHold, .nearInvalidation, .insertsNotHeld, .wrongPick, .r11Ignored, .survivorStays, .gapRowHeld,
      .olderEndKeepsAbove, .endByEntryEdge, .staleContentSize, .refreshEndsBeforeRows, .bandClosingNotHeld,
      .bandReturnFromOffset, .closingIgnoresBounceEnd,
      .partialBandNotHeld, .endShrinkClamped, .endSpaceTrimWhileDecelerating, .survivorAboveScreen,
      .closingRowAboveScreen, .closingRowInBand, .postBelowAboveScreen, .endShowsNoPost, .restoreOffScreen,
      .endCheckUnaligned, .showsUnaligned, .placementUnaligned, .exceptionAfterTouch, .exceptionAfterScroll,
      .exceptionAfterInsetChange, .exceptionOnNewerEnd, .exceptionNeighbourOffScreen, .exceptionOnHeldFill,
      .ownTouchClearsToken, .keptRowOnlyByException:
      // Not compensation mutants (`compensationMutant` is nil for them).
      setOffsetY(collectionView.contentOffset.y + delta)
    }
  }

  func setOffsetY(_ y: CGFloat) {
    guard let collectionView else { return }
    isAdjusting = true
    UIView.performWithoutAnimation {
      collectionView.contentOffset.y = y
    }
    isAdjusting = false
  }

  // MARK: Batches

  /// Applies one store batch in one step, synchronously inside the store's display-link tick.
  func apply(_ batch: TimelineApplyBatch) {
    guard let heightCache, collectionView != nil else {
      // Not laid out yet: only follow the row order; the first layout measures what it shows.
      ids = batch.rowIDs
      rebuildIndex()
      applyScrollRequests(batch)
      return
    }
    let structural = !batch.insertedIDs.isEmpty || !batch.removedIDs.isEmpty
    logBatch(batch)
    // The upper-half exception (`upperHalfException`) before the usual rules, which hold wherever it does not.
    let tokenFill = upperHalfException(batch)
    let belowFill = tokenFill?.reference ?? referenceBelowFilledRow(batch)
    // The posts landed above the row kept, so the reading position this batch reports says which side they came from.
    keptBelowFill = (mutant == .keptRowOnlyByException ? tokenFill?.reference : belowFill)?.id
    defer { keptBelowFill = nil }
    let filledRow = belowFill ?? referenceOpening(batch) ?? referenceAboveFilledGap(batch)
    let reference = filledRow ?? referenceSurviving(batch.removedIDs)
    let kept = (reference ?? compensationReference())?.id
    let measuresGrowth = batch.heightChanges.values.contains { $0 == nil }
    preservingAnchor(reference: reference, mutable: true, measuresGrowth: measuresGrowth) {
      let changes = updatedHeights(batch, heightCache)
      for id in batch.removedIDs { heightCache.forget(id) }
      if structural {
        applyStructure(batch)
      } else {
        layout.updateHeights(changes)
      }
    }
    applyScrollRequests(batch)
    trimEndSpace()
    // Rows this batch inserted near the screen are measured now, against the post the batch held: after a gap
    // load (or any insert or removal) a fresh R6 pick can be one of the new, still estimated rows, and
    // compensating against it would move the held post by their estimate error (TL-1 b, decision 0002). A
    // scroll request moved the content on purpose, so the pick is fresh then.
    ensureMeasured(holding: structural && batch.scrollRequests.isEmpty ? reference?.id : nil)
    // Told once the batch is laid out and measured, so the trace reads the rows where the batch left them.
    reportTapTokenFill(batch, kept: kept, anchoring: tokenFill)
    // A restore whose row this batch brought (a relaunch whose first page applies in the source's first tick), or a
    // jump the source requested with this batch (jump to newest), lands before the frame that shows it, and before
    // the reading position is reported: the list not restored yet is no reading position.
    if source.pendingRestore != nil, structural || !source.pendingRestoreHolds { applyPendingRestore() }
    followNewest()
    reportReadingAnchor()
    showLoadEnds()
    endRefreshingWhenShown()
  }

  /// New heights of the batch's updated rows that were measured before, by layout index.
  private func updatedHeights(_ batch: TimelineApplyBatch, _ heightCache: RowHeightCache) -> [Int: CGFloat] {
    var changes: [Int: CGFloat] = [:]
    for id in batch.updatedIDs where heightCache.isMeasured(id) {
      guard let index = indexByID[id] else { continue }
      let old = heightCache.height(id)
      switch batch.heightChanges[id] {
      case .some(.some(let points)):
        // Announced growth: applied from the delta now (no measuring in the frame), verified by a
        // measurement in an idle frame.
        changes[index] = heightCache.assume(id, height: old + CGFloat(points))
      case .some(.none):
        // Growth of unknown size (user-started expand): measured now.
        guard let row = source.row(id) else { continue }
        let new = heightCache.measure(row)
        if new != old { changes[index] = new }
      case .none:
        // Other updates keep the height by the layout policy (4.5 a); re-checked in an idle frame.
        heightCache.markStale(id)
      }
    }
    return changes
  }

  private func logBatch(_ batch: TimelineApplyBatch) {
    guard diagnostics != nil else { return }
    let growth = batch.heightChanges.map { "\($0.key.rawValue):\($0.value.map { String($0) } ?? "?")" }
    log(
      "batch", delta: batch.scrollDelta, rows: batch.layoutChangedRows,
      detail: "updated \(batch.updatedIDs.count) growth [\(growth.joined(separator: " "))]")
  }

  /// Scripted-scroll contract (`TimelineScrollRequest`): after this batch's compensation, in the same
  /// update, the content moves by exactly the requested deltas (unrounded, not animated).
  private func applyScrollRequests(_ batch: TimelineApplyBatch) {
    guard !batch.scrollRequests.isEmpty else { return }
    restoredReferenceEnded(.scripted)
    endTapToken(.scrollRequest)
    endFollowing()
    if let collectionView { setOffsetY(collectionView.contentOffset.y + batch.scrollDelta) }
    for request in batch.scrollRequests { source.didApplyScroll(request.id) }
  }

  /// Inserts and removals without animation; heights for the new order.
  private func applyStructure(_ batch: TimelineApplyBatch) {
    guard let collectionView else { return }
    let deleted = batch.removedIDs.compactMap { indexByID[$0] }.map { IndexPath(item: $0, section: 0) }
    UIView.performWithoutAnimation {
      collectionView.performBatchUpdates {
        ids = batch.rowIDs
        rebuildIndex()
        updateLayoutHeights()
        // UIKit reads the content size when the batch ends, and clamps the offset into it then.
        reserveEndSpace(runningEndReservation, report: false)
        let inserted = batch.insertedIDs.compactMap { indexByID[$0] }.map { IndexPath(item: $0, section: 0) }
        collectionView.deleteItems(at: deleted)
        collectionView.insertItems(at: inserted)
      }
    }
  }

  /// The first posts of a list that showed only its end row open at the top, where that row stood: kept in place, the
  /// end row would push them above the screen.
  private func referenceOpening(_ batch: TimelineApplyBatch) -> Reference? {
    guard ids == [HomeTimelineSource.gapRowID], let first = batch.rowIDs.first, first != ids[0] else { return nil }
    return Reference(id: first, offset: layout.top(of: 0) - rulerY)
  }

  /// A gap load whose gap row is the row the list keeps in place (decision 0002, "Gap load"): the nearest row above the
  /// gap that stays (not removed in this batch, nor another gap row it fills) keeps its place instead, so the post
  /// partly shown above the gap does not move and the loaded posts push the gap row down. Every gap row the batch
  /// fills counts. Any other anchor is kept by the usual rule.
  private func referenceAboveFilledGap(_ batch: TimelineApplyBatch) -> Reference? {
    guard !batch.filledGaps.isEmpty, mutant != .gapRowHeld, let reference = compensationReference(),
      batch.filledGaps.contains(reference.id), let index = indexByID[reference.id]
    else { return nil }
    let skipped = Set(batch.removedIDs).union(batch.filledGaps)
    var above = index - 1
    while above >= 0 && skipped.contains(ids[above]) { above -= 1 }
    guard above >= 0 else { return nil }
    return Reference(id: ids[above], offset: layout.top(of: above) - rulerY)
  }

  // MARK: Measuring ahead

  /// Measures every unmeasured row within `prefetchScreens` viewport heights of the visible area, so
  /// rows never enter the screen with an estimated height. Estimate-to-measured changes above the
  /// anchor are compensated like any other height change. `holding`: the row to compensate against (the post a
  /// structural batch just held) instead of the compensation reference picked afresh.
  func ensureMeasured(holding held: TimelineRowID? = nil) {
    guard let collectionView, let heightCache, collectionView.bounds.height > 0, layout.count == ids.count else {
      return
    }
    let margin = collectionView.bounds.height * prefetchScreens
    for _ in 0..<8 {
      let range = layout.indices(
        from: collectionView.contentOffset.y - margin,
        to: collectionView.contentOffset.y + collectionView.bounds.height + margin)
      let missing = range.filter { !heightCache.isMeasured(ids[$0]) }
      guard !missing.isEmpty else { return }
      log("measureNear", rows: missing.map { ids[$0] })
      let reference = held.flatMap(heldReference)
      preservingAnchor(reference: reference) {
        var changes: [Int: CGFloat] = [:]
        for index in missing {
          guard let row = source.row(ids[index]) else { continue }
          changes[index] = heightCache.measure(row)
        }
        layout.updateHeights(changes)
      }
    }
  }

  /// `id` at its current offset from the ruler, as a compensation reference.
  private func heldReference(_ id: TimelineRowID) -> Reference? {
    indexByID[id].map { Reference(id: id, offset: layout.top(of: $0) - rulerY) }
  }

  /// Measures the rows around the current reference (used after a size or width change).
  func measureAroundReference() {
    guard let collectionView, let heightCache, let reference = currentReference(),
      let index = indexByID[reference.id]
    else { return }
    let rowsPerScreen = Int(collectionView.bounds.height / 40) + 1
    for nearby in max(0, index - rowsPerScreen)..<min(ids.count, index + 2 * rowsPerScreen) {
      if let row = source.row(ids[nearby]) { heightCache.measure(row) }
    }
  }
}

extension CollectionTimelineController: UICollectionViewDelegate {
  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    defer { lastScrollOffsetY = scrollView.contentOffset.y }
    guard !isAdjusting else { return }
    log("scroll")
    // An offset change with no finger and no momentum is no user's scroll (an inset change, a clamp); a scroll-to-top
    // tap ended the reference at the tap (`scrollViewShouldScrollToTop`).
    let motion = scrollMotion
    let byUser = motion.map { $0.tracking || $0.decelerating } == true
    restoredReferenceEnded(byUser ? .userScroll : .offsetChanged)
    endTapToken(motion?.tracking == true ? .tracking : motion?.decelerating == true ? .deceleration : .foreignOffset)
    if byUser {
      movedByUser = true
    } else if !isAtTop, !momentum.isClosing {
      endFollowing()
    }
    trimEndSpace()
    ensureMeasured()
    reportReadingAnchor()
    showLoadEnds()
    trackScrollDirection(scrollView)
  }

  /// The user tapped the status bar: the list scrolls to its top, animated, with no finger and no momentum, so the
  /// offset changes that follow look like an inset change's. The tap itself is the user's scroll; ended here, no flag
  /// is left for a later offset change to misread when the list is already at its top.
  func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
    restoredReferenceEnded(.userScroll)
    endTapToken(.scrollToTop)
    // At its top already the list does not scroll, and `scrollViewDidScrollToTop` does not come.
    if isAtTop { movedByUser = true }
    return true
  }

  func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
    movedByUser = true
  }

  /// A drag began: the tap token ends even when the drag's first offset change comes later.
  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    endTapToken(.tracking)
  }

  /// The insets changed (a refresh control's band, the bars): the reader's place is no longer the one they tapped in.
  func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
    endTapToken(.foreignOffset)
  }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    if !decelerate { scrollDidStop() }
  }

  /// The list stopped decelerating: among them the bounce that took it back to its top after the refresh control ended
  /// there during the bounce, which reports no scroll animation's end (`noteBandReturn()`).
  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    scrollDidStop()
    if mutant != .closingIgnoresBounceEnd { bandReturnRunning = false }
  }

  /// UIKit's own scroll animation ended: among them the return to the list's top after the refresh control ended
  /// there, which the hold waits for (`bandReturnRunning`).
  func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
    bandReturnRunning = false
  }
}
