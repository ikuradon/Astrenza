import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// Checks the home workload adds (decision 0002, M2b-6b).
extension ContainerSimulation {
  /// The batch only appends rows below every row it kept, and removes none: an older page below the last row.
  static func onlyAppends(_ batch: TimelineApplyBatch) -> Bool {
    guard batch.removedIDs.isEmpty else { return false }
    let inserted = Set(batch.insertedIDs)
    guard let lastKept = batch.rowIDs.lastIndex(where: { !inserted.contains($0) }) else { return true }
    return batch.rowIDs.prefix(lastKept + 1).allSatisfy { !inserted.contains($0) }
  }

  /// The rows and their laid-out heights at the start of a frame.
  typealias RowsBefore = (ids: [TimelineRowID], heights: [CGFloat])

  /// When a batch of this frame removed the anchored row `id` (a removal the user asked to see), the next row below
  /// it that survived, and how far below the removed row's top it was: the container holds that row where it was
  /// (`referenceSurviving`).
  func survivorBelow(removed id: TimelineRowID, rowsBefore: RowsBefore) -> (id: TimelineRowID, below: Double)? {
    let removed = Set(frameBatches.flatMap(\.removedIDs))
    guard removed.contains(id), rowsBefore.heights.count == rowsBefore.ids.count,
      let index = rowsBefore.ids.firstIndex(of: id),
      let survivor = rowsBefore.ids[(index + 1)...].firstIndex(where: { !removed.contains($0) })
    else { return nil }
    let below = rowsBefore.heights[index..<survivor].reduce(0) { $0 + Double($1) }
    return (rowsBefore.ids[survivor], below)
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
