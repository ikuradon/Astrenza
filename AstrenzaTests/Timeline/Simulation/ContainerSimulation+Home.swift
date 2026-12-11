import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// Checks the home workload adds (decision 0002, M2b-6b).
extension ContainerSimulation {
  /// The batch only appends rows below every row it kept, and removes none: an older page below the last row. A home
  /// gap row at the bottom (UX-3) does not count as kept: older posts land above it, and only it moves down.
  static func onlyAppends(_ batch: TimelineApplyBatch) -> Bool {
    guard batch.removedIDs.isEmpty else { return false }
    let inserted = Set(batch.insertedIDs)
    guard
      let lastKept = batch.rowIDs.lastIndex(where: {
        !inserted.contains($0) && HomeGap.lowerBound(of: $0) == nil && $0 != HomeTimelineSource.gapRowID
      })
    else { return true }
    return batch.rowIDs.prefix(lastKept + 1).allSatisfy { !inserted.contains($0) }
  }

  /// The rows and their laid-out heights at the start of a frame.
  typealias RowsBefore = (ids: [TimelineRowID], heights: [CGFloat])

  /// When a batch of this frame removed the anchored row `id` (a removal the user asked to see, or a loaded gap row),
  /// the row that takes over and where it must be, relative to the removed row's top before the frame (decision
  /// 0002, "Removed anchor"): the next surviving row below takes the removed row's place (0); with none below, the
  /// nearest surviving row above does.
  func survivorBelow(removed id: TimelineRowID, rowsBefore: RowsBefore) -> (id: TimelineRowID, below: Double)? {
    let removed = Set(frameBatches.flatMap(\.removedIDs))
    guard removed.contains(id), rowsBefore.heights.count == rowsBefore.ids.count,
      let index = rowsBefore.ids.firstIndex(of: id)
    else { return nil }
    if let survivor = rowsBefore.ids[(index + 1)...].first(where: { !removed.contains($0) }) {
      return (survivor, 0)
    }
    guard let above = rowsBefore.ids[..<index].last(where: { !removed.contains($0) }) else { return nil }
    return (above, 0)
  }

  /// When a batch of this frame loads gap row `id` and that row is the anchor, the row right above it before the frame
  /// and its height: it keeps its place (decision 0002, "Gap load").
  func rowAboveFilledGap(_ id: TimelineRowID, rowsBefore: RowsBefore) -> (id: TimelineRowID, height: Double)? {
    guard frameBatches.contains(where: { $0.filledGap == id }), rowsBefore.heights.count == rowsBefore.ids.count,
      let index = rowsBefore.ids.firstIndex(of: id), index > 0
    else { return nil }
    return (rowsBefore.ids[index - 1], Double(rowsBefore.heights[index - 1]))
  }

  /// No measured row changed height in this frame unless one of its batches announced it for that row.
  func checkDeclaredHeights(_ before: [TimelineRowID: CGFloat]) {
    let declared = Set(frameBatches.flatMap { $0.heightChanges.keys })
    let after = measuredHeights()
    let changed = before.compactMap { id, height -> String? in
      guard let now = after[id], abs(now - height) > Self.geometryNoise, !declared.contains(id) else { return nil }
      return "\(id.rawValue.prefix(8)) \(Self.format(Double(height)))->\(Self.format(Double(now)))"
    }
    guard !changed.isEmpty else { return }
    record(.undeclaredHeightChange, changed.sorted().joined(separator: ", "))
  }
}
