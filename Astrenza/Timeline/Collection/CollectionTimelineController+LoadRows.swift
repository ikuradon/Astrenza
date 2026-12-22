import HomeTimeline
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Load rows (the scan row and gap rows): the end a tap loads and the arrow that shows it, by the half-screen rule
/// (decision 0002, "Gap load"), and the row the list keeps in place when an older end's posts land below the row.
extension CollectionTimelineController {
  /// A tap on load row `id`: the end comes from where the row is at the tap (`LoadEnd.at(row:viewport:)` over the row's
  /// layout frame and the area between the insets, both in layout coordinates, so the checker's replay of the same
  /// numbers agrees to the bit). The tap is the user's: the restored row stops holding at the tap itself, since a short
  /// tap on a button may never show as tracking in a frame. A source that loads only the newer end for the row gets the
  /// newer end. The last tap's token ends at any tap (`otherTap`), and a tap on the older end of a row whose source
  /// accepts it creates the new one (the upper-half exception, `CollectionTimelineController+TapToken`); the
  /// `exceptionOnNewerEnd` mutant creates one for either end.
  func loadRowTapped(_ id: TimelineRowID) {
    restoredReferenceEnded(.touch)
    endTapToken(.otherTap)
    // The reader is at this row now: posts coming in at the top must not take the list away from its fill.
    endFollowing()
    showLoadEnds()
    guard var tap = loadTap(id) else {
      source.loadGap(id, end: .newer)
      return
    }
    let accepts = source.acceptsOlderEnd(for: id)
    if accepts && (tap.end == .older || mutant == .exceptionOnNewerEnd) {
      tap = tap.with(token: beginTapToken(for: id))
    }
    source.loadRowTapped(tap)
    source.loadGap(id, end: accepts ? tap.end : .newer)
  }

  /// Points the arrow of every load row on screen at the end its tap loads now. From the same call as the tap
  /// (`loadTap(_:)`), whenever the rows or the offset moved and once per frame, so the arrow never shows another end than
  /// the tap takes; it changes what the row draws, never its height.
  func showLoadEnds() {
    guard let collectionView, layout.count == ids.count else { return }
    let offset = collectionView.contentOffset.y
    for index in layout.indices(from: offset, to: offset + collectionView.bounds.height) {
      guard let row = source.row(ids[index]), !row.content.isPost else { continue }
      let end = source.acceptsOlderEnd(for: row.id) ? loadTap(row.id)?.end ?? .newer : .newer
      if row.loadEnd != end { row.loadEnd = end }
    }
  }

  /// The tap on row `id` as the list sees it now; `nil` while the row is not laid out.
  func loadTap(_ id: TimelineRowID) -> TimelineLoadTap? {
    guard let collectionView, layout.count == ids.count, let index = indexByID[id] else { return nil }
    let frame = layout.frame(of: index)
    let insets = collectionView.adjustedContentInset
    let offset = collectionView.contentOffset.y
    let viewport = ProbeViewport(
      minY: Double(offset + insets.top), maxY: Double(offset + collectionView.bounds.height - insets.bottom))
    let row = RowFrame(rowID: id, minY: Double(frame.minY), height: Double(frame.height))
    var end = LoadEnd.at(row: row, viewport: viewport)
    if mutant == .endByEntryEdge { end = row.minY < (viewport.minY + viewport.maxY) / 2 ? .older : .newer }
    return TimelineLoadTap(
      rowID: id, end: end == .older ? .older : .newer, rowMinY: row.minY, rowHeight: row.height,
      viewportMinY: viewport.minY, viewportMaxY: viewport.maxY)
  }

  /// An older-end load whose filled row is the row the list keeps in place (decision 0002, "Gap load"): the row's lower
  /// neighbour, the nearest row below it that stays (not removed in this batch, nor another row it fills, nor a row it
  /// inserts), keeps its place instead, so the post being read below the row does not move and the loaded posts push
  /// the row and everything above it up. Taken before the removed-anchor rule: the scan row often leaves in its last
  /// fill's batch, and that rule would keep the first loaded post instead. Any other reference is kept by the usual
  /// rule: the post at the top of the screen never moves, and the posts land below the row.
  func referenceBelowFilledRow(_ batch: TimelineApplyBatch) -> Reference? {
    guard let reference = compensationReference(), batch.filledGaps.contains(reference.id),
      batch.end(of: reference.id) == .older, let index = indexByID[reference.id]
    else { return nil }
    if mutant == .olderEndKeepsAbove { return nil }
    let skipped = Set(batch.removedIDs).union(batch.filledGaps).union(batch.insertedIDs)
    var below = index + 1
    while below < ids.count && skipped.contains(ids[below]) { below += 1 }
    guard below < ids.count else { return nil }
    return Reference(id: ids[below], offset: layout.top(of: below) - rulerY)
  }
}
