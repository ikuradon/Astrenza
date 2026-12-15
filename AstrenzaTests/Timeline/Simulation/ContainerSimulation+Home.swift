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

  /// The rows and their laid-out heights in the layout a frame's batches meet: after the frame's scroll, which can
  /// measure rows that were estimated when the frame began (the container applies its rules to that layout).
  typealias RowsBefore = (ids: [TimelineRowID], heights: [CGFloat])

  /// The checks the home and profile workloads add: an older page may land during a momentum, and every height change
  /// is declared.
  func checkAsAWorkload() {
    allowsAppendsWhileDecelerating = true
    checksUndeclaredHeightChanges = true
  }

  /// When a batch of this frame removed the anchored row `id` (a removal the user asked to see, a loaded gap row, or a
  /// removal that waited on screen until this frame's motion took the row off it), the row that takes over and where it
  /// must be, relative to the removed row's top `top` (window coordinates, before the frame's motion `motion`). A row
  /// still on screen after the motion is replaced in place (decision 0002, "Removed anchor", `inPlace`): the next
  /// surviving row below takes its place; with none below, the nearest surviving row above does. A row the motion took
  /// off screen was no longer the anchor when its removal applied, so the survivor keeps its own place, moved only by
  /// the motion.
  func survivor(removed id: TimelineRowID, top: Double, motion: Double, rowsBefore: RowsBefore) -> Survivor? {
    let removed = Set(frameBatches.flatMap(\.removedIDs))
    guard removed.contains(id), rowsBefore.heights.count == rowsBefore.ids.count,
      let index = rowsBefore.ids.firstIndex(of: id)
    else { return nil }
    let survivorIndex =
      rowsBefore.ids.indices[(index + 1)...].first { !removed.contains(rowsBefore.ids[$0]) }
      ?? rowsBefore.ids.indices[..<index].last { !removed.contains(rowsBefore.ids[$0]) }
    guard let survivorIndex else { return nil }
    let screen = collectionView.convert(collectionView.bounds, to: window)
    let moved = top + motion
    let height = Double(rowsBefore.heights[index])
    guard moved + height <= Double(screen.minY) || moved >= Double(screen.maxY) else {
      return Survivor(id: rowsBefore.ids[survivorIndex], below: 0, inPlace: true)
    }
    let between = rowsBefore.heights[min(index, survivorIndex)..<max(index, survivorIndex)].reduce(0) {
      $0 + Double($1)
    }
    return Survivor(
      id: rowsBefore.ids[survivorIndex], below: survivorIndex > index ? between : -between, inPlace: false)
  }

  struct Survivor {
    let id: TimelineRowID
    let below: Double
    let inPlace: Bool
  }

  /// When a batch of this frame fills gap row `id` and that row is the anchor, the row the container keeps in its place
  /// and how far above the gap row's top that row's top is in the layout the batch met: the nearest row above the gap
  /// that the frame's batches neither remove nor fill (decision 0002, "Gap load"). `nil` when no row above it stays:
  /// the container then keeps the gap row by the removal rule, as any other anchor.
  func rowAboveFilledGap(_ id: TimelineRowID, rowsBefore: RowsBefore) -> (id: TimelineRowID, distance: Double)? {
    let filled = Set(frameBatches.flatMap(\.filledGaps))
    guard filled.contains(id), rowsBefore.heights.count == rowsBefore.ids.count,
      let index = rowsBefore.ids.firstIndex(of: id)
    else { return nil }
    let skipped = filled.union(frameBatches.flatMap(\.removedIDs))
    guard let above = rowsBefore.ids.indices[..<index].last(where: { !skipped.contains(rowsBefore.ids[$0]) }) else {
      return nil
    }
    let distance = rowsBefore.heights[above..<index].reduce(0) { $0 + Double($1) }
    return (rowsBefore.ids[above], distance)
  }

  /// The row that takes an anchored row's place in a batch, its window top, and whether the container keeps it there.
  struct TakeOver {
    let id: TimelineRowID
    let minY: Double
    let isKept: Bool
  }

  /// When a batch of this frame filled the anchored gap row `id` or removed the anchored row `id`, the row that takes its
  /// place and its window top, from `id`'s top `top` before the frame's motion `motion`, and whether the container keeps
  /// that row there (not when the motion took the removed row off screen first); `nil` when the batch did neither.
  func rowTakingOver(_ id: TimelineRowID, top: Double, motion: Double, rowsBefore: RowsBefore) -> TakeOver? {
    if let above = rowAboveFilledGap(id, rowsBefore: rowsBefore) {
      // A gap load whose gap row was the anchor keeps the row above it where it was (decision 0002, "Gap load").
      gapAnchorHolds += 1
      return TakeOver(id: above.id, minY: top - above.distance, isKept: true)
    }
    guard let survivor = survivor(removed: id, top: top, motion: motion, rowsBefore: rowsBefore) else { return nil }
    // The container puts the survivor (below, else above) where the removed row was, unless the motion took that row
    // off screen first.
    if survivor.inPlace { anchorRemovals += 1 }
    return TakeOver(id: survivor.id, minY: top + survivor.below, isKept: survivor.inPlace)
  }

  /// When a batch of this frame changed the height of the pinned row `id` (declared, measured or by a delta, and laid
  /// out at another height), the row the container compensated against and its top in window coordinates: the R6 top
  /// anchor of the layout the batch met (after this frame's scroll), when that is another row; `nil` otherwise. A
  /// moving phase pins and judges that row from there, not the pinned row's old top against its new height: when the
  /// scroll takes the row past the ruler, the container keeps the next row and the pinned row grows upwards, so its
  /// old top with the new height overlaps the screen where it no longer is and reads as a jump (the rule the probe
  /// follows at such a batch, `AnchorHandoff.batchSuccessor`).
  func rowKeptAtGrowth(of id: TimelineRowID, geometry: LayoutSnapshot) -> (id: TimelineRowID, minY: Double)? {
    guard frameBatches.contains(where: { $0.heightChanges.keys.contains(id) }), let before = geometry.frame(of: id),
      let index = controller.indexByID[id], index < controller.layout.count,
      abs(controller.layout.heights[index] - before.height) > Self.geometryNoise,
      let top = rowAnchoredAfterScroll(geometry), top.id != id
    else { return nil }
    return top
  }

  /// R6's pick (`AnchorPicker.topAnchor`) of the layout the frame's batches met (`geometry`, taken after the frame's
  /// scroll), over the same visible area as the container's reference, and its top in window coordinates there.
  func rowAnchoredAfterScroll(_ geometry: LayoutSnapshot) -> (id: TimelineRowID, minY: Double)? {
    let insets = controller.barInsets
    guard
      let top = geometry.topAnchor(
        rulerY: geometry.bounds.minY + insets.top, bottomY: geometry.bounds.maxY - insets.bottom)
    else { return nil }
    return (top.frame.rowID, Double(viewport.minY) + top.offset)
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
