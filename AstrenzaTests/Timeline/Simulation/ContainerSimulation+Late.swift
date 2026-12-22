import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

extension ContainerSimulation {
  /// Rule R11, judged from the geometry before this frame's batches (after the user's motion): every late insert
  /// (`isLateInsert`: a row of the synthetic source's `l` stream, or one the home source inserted late; with
  /// `judgesLateInsertsByPosition`, also any row inserted between kept rows) landed at a boundary at or above
  /// the ruler or below the collection view's bounds, and every late removal (`isLateRemoval`) was there.
  func checkLateChangesOffScreen(_ geometry: LayoutSnapshot) {
    let top = geometry.ruler + Self.threshold
    var onScreen: [String] = []
    for batch in frameBatches {
      var late = Set(batch.insertedIDs.filter(isLateInsert))
      if judgesLateInsertsByPosition { late.formUnion(Self.insertedBetweenKeptRows(batch)) }
      late = late.filter { !isAskedChange(batch, $0) }
      for (index, id) in batch.rowIDs.enumerated() where late.contains(id) {
        guard index > 0 else {
          // Above the first row: the content's top.
          if top < 0 && geometry.bounds.maxY > 0 { onScreen.append("insert above the first row") }
          continue
        }
        let above = batch.rowIDs[index - 1]
        guard !late.contains(above), let frame = geometry.frame(of: above) else { continue }
        if frame.maxY > top && frame.maxY < geometry.bounds.maxY {
          onScreen.append("insert below \(above.rawValue) at \(Self.format(Double(frame.maxY - geometry.ruler)))")
        }
      }
      onScreen += lateRemovalsOnScreen(batch, geometry)
    }
    guard !onScreen.isEmpty else { return }
    record(.lateChangeOnScreen, onScreen.joined(separator: ", ") + " pt from the ruler; \(state())")
  }

  private func lateRemovalsOnScreen(_ batch: TimelineApplyBatch, _ geometry: LayoutSnapshot) -> [String] {
    batch.removedIDs.filter { isLateRemoval($0) && !isAskedChange(batch, $0) }.compactMap { id in
      guard let frame = geometry.frame(of: id), frame.maxY > geometry.ruler + Self.threshold,
        frame.minY < geometry.bounds.maxY
      else { return nil }
      return "removal of \(id.rawValue) at \(Self.format(Double(frame.minY - geometry.ruler)))"
    }
  }

  /// Rows the batch inserted with a row it kept above them and one below: neither a top insert nor an append, so
  /// R11 applies to them.
  static func insertedBetweenKeptRows(_ batch: TimelineApplyBatch) -> Set<TimelineRowID> {
    let inserted = Set(batch.insertedIDs)
    guard let first = batch.rowIDs.firstIndex(where: { !inserted.contains($0) }),
      let last = batch.rowIDs.lastIndex(where: { !inserted.contains($0) }), first < last
    else { return [] }
    return Set(batch.rowIDs[first...last].filter { inserted.contains($0) })
  }
}
