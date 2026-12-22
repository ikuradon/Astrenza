import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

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

  /// The checks the home and profile workloads add: an older page may land during a momentum, and every height change
  /// is declared. Their reader goes to the top at times, and the checks keep the post being read there too, so the list
  /// follows nothing (`HomeFollowTests`).
  func checkAsAWorkload() {
    controller.followMotion = .off
    allowsAppendsWhileDecelerating = true
    checksUndeclaredHeightChanges = true
  }

  /// No measured row changed height in this decelerating frame.
  func checkHeldHeights(_ before: [TimelineRowID: CGFloat]) {
    let after = measuredHeights()
    let changed = before.compactMap { id, height -> String? in
      guard let now = after[id], now != height else { return nil }
      return "\(id.rawValue) \(Self.format(Double(height)))->\(Self.format(Double(now)))"
    }
    guard !changed.isEmpty else { return }
    record(.heightChangedWhileDecelerating, changed.sorted().joined(separator: ", "))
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

  /// No batch of a decelerating frame inserted or removed rows.
  func checkNoStructureChange() {
    let changed = frameBatches.filter {
      (!$0.insertedIDs.isEmpty || !$0.removedIDs.isEmpty) && !(allowsAppendsWhileDecelerating && Self.onlyAppends($0))
    }
    guard !changed.isEmpty else { return }
    let detail = changed.map { "+\($0.insertedIDs.count) -\($0.removedIDs.map(\.rawValue))" }
    record(.structureChangedWhileDecelerating, detail.joined(separator: ", ") + "; \(state())")
  }
}
