import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The anchor check's rule (TL-1 b), judged once per frame. Before the frame the reference R is the row the container
/// keeps: the restored row while a relaunch restore holds, else R6's pick (`AnchorPicker.topAnchor`) of the layout, as
/// `currentReference()` picks it. Every change the container makes keeps one row in place, picked from the layout that
/// change meets the way the container picks it: a measurement keeps the reference (the row a structural batch held, the
/// restored row, else R6's pick); a batch keeps R6's pick, or, when it fills that gap row, the nearest row above it the
/// batch keeps, or, when it removes that row, the next row below it the batch keeps (else above) at the removed row's
/// top; a restore puts its row at its saved offset. The user's scroll and a batch's scroll requests move the kept row by
/// the commanded distance. From change to change the expected offset passes to the next kept row through the distance
/// between the two rows in the layout that change meets, so whatever moved a row in between stays in the difference.
/// At the end of the frame the last kept row must be at its expected offset within 1 pt; the expectation carries into
/// the next frame, so drifts below the threshold add up too.
///
/// Not judged per step against the row's actual place: a step that resets the expectation to where a row is drops the
/// error before it, and a movement split between steps passes each of them.
@MainActor
final class AnchorChain {
  /// A row the container keeps and the offset from the ruler where it must be.
  struct Kept {
    let id: TimelineRowID
    var offset: Double
  }

  private unowned let sim: ContainerSimulation
  private var controller: CollectionTimelineController { sim.controller }
  /// The row kept last and its expected offset; `nil` before the phase's first frame or after the row was lost.
  private(set) var kept: Kept? {
    didSet {
      if let id = kept?.id, keptInFrame.last != id { keptInFrame.append(id) }
    }
  }
  /// The rows kept in the current frame, in order, from R to the row judged.
  private(set) var keptInFrame: [TimelineRowID] = []
  /// R, the row the current frame began with.
  private var reference: TimelineRowID?
  /// The restored row while a relaunch restore holds it: until the first touch or scroll, a scroll request, or its
  /// removal (`CollectionTimelineController.restoredReferenceEnded`).
  private var restored: TimelineRowID?
  /// The layout the last change met: a measurement that meets the same layout belongs to that change.
  private var lastLayout: LayoutSnapshot?
  /// While a batch applies: the row its measurements keep (the batch's kept row after a structural batch without
  /// scroll requests, as `ensureMeasured(holding:)`), and the restore that was pending when it began.
  private var batch: (held: TimelineRowID?, restore: (anchor: TimelineAnchor, holds: Bool)?)?
  /// Whether the frame already recorded that no row could be kept.
  private var lostInFrame = false
  /// Batches that removed the row they would have kept, so that a surviving row took its place.
  private(set) var anchorRemovals = 0
  /// Batches that filled the gap row they would have kept, so that the row above it was kept.
  private(set) var gapAnchorHolds = 0
  /// Frames that ended on another row than they began with.
  private(set) var handoffs = 0

  init(_ sim: ContainerSimulation) {
    self.sim = sim
  }

  /// A phase starts: the row kept is R6's pick where it is now, or `restored` (a relaunch restore's row, which the
  /// container holds until the first touch or scroll) where it is now.
  func begin(restored: TimelineRowID? = nil) {
    let layout = LayoutSnapshot(controller: controller)
    self.restored = restored
    lastLayout = nil
    batch = nil
    kept = (restored ?? layout.anchor).flatMap { id in layout.offset(of: id).map { Kept(id: id, offset: $0) } }
  }

  /// Before the frame: R and where it must be.
  func beginFrame() {
    lostInFrame = false
    keptInFrame = kept.map { [$0.id] } ?? []
    let layout = LayoutSnapshot(controller: controller)
    lastLayout = layout
    if kept == nil {
      kept = layout.anchor.flatMap { id in layout.offset(of: id).map { Kept(id: id, offset: $0) } }
    }
    keep(reference(in: layout), in: layout)
    reference = kept?.id
  }

  /// The user's scroll: the content moves up by `points`. It ends a restore's hold.
  func scroll(by points: CGFloat) {
    kept?.offset -= Double(points)
    if points != 0 { restored = nil }
  }

  /// A touch on the list ends a restore's hold (the container's `pollMomentum`, at the start of the tick).
  func touch() { restored = nil }

  /// The container is about to measure a row: the first measurement in a layout starts a change that keeps the
  /// reference in place (`ensureMeasured`, `measureAhead`, a type size or width rebuild).
  func willMeasure() {
    let layout = LayoutSnapshot(controller: controller)
    guard !layout.isSameLayout(as: lastLayout) else { return }
    lastLayout = layout
    keep(batch?.held ?? reference(in: layout), in: layout)
  }

  /// A batch is about to apply to `layout`'s rows: the row it keeps, by the container's rules (decision 0002, "Removed
  /// anchor", "Gap load"), and the commanded motion of its scroll requests.
  func batchWillApply(_ applied: TimelineApplyBatch) {
    let layout = LayoutSnapshot(controller: controller)
    lastLayout = layout
    let removed = Set(applied.removedIDs)
    let filled = Set(applied.filledGaps)
    let base = reference(in: layout)
    if let restored, removed.contains(restored) { self.restored = nil }
    if let base, filled.contains(base),
      let above = layout.nearestRow(to: base, below: false, skipping: removed.union(filled))
    {
      gapAnchorHolds += 1
      keep(above, in: layout)
    } else if let base, removed.contains(base) {
      keep(base, in: layout)
      let survivor =
        layout.nearestRow(to: base, below: true, skipping: removed)
        ?? layout.nearestRow(to: base, below: false, skipping: removed)
      if let survivor, let offset = kept?.offset {
        anchorRemovals += 1
        kept = Kept(id: survivor, offset: offset)
      } else {
        lose("no row survives the removal of \(base.rawValue)")
      }
    } else {
      keep(base, in: layout)
    }
    if !applied.scrollRequests.isEmpty {
      kept?.offset -= Double(applied.scrollDelta)
      restored = nil
    }
    let structural = !applied.insertedIDs.isEmpty || !applied.removedIDs.isEmpty
    let restore = sim.source.pendingRestore.map { (anchor: $0, holds: sim.source.pendingRestoreHolds) }
    batch = (structural && applied.scrollRequests.isEmpty ? kept?.id : nil, restore)
  }

  /// The batch applied: a restore it landed puts its row at the saved offset.
  func batchDidApply() {
    if let restore = batch?.restore, sim.source.pendingRestore == nil {
      kept = Kept(id: restore.anchor.rowID, offset: Double(restore.anchor.offset))
      restored = restore.holds ? restore.anchor.rowID : nil
    }
    batch = nil
  }

  /// At the end of the frame: the last kept row against where it must be. Returns the row judged.
  func judge() -> TimelineRowID? {
    guard let kept else {
      if !lostInFrame { lose("no row was kept") }
      return nil
    }
    defer { if kept.id != reference { handoffs += 1 } }
    guard let index = controller.indexByID[kept.id], index < controller.layout.count else {
      sim.record(.anchorLost, "\(kept.id.rawValue) is not in the list; \(sim.state())")
      self.kept = nil
      return kept.id
    }
    // Where the screen shows it: its cell when it has one, not its layout frame alone, since UIKit can draw a cell at
    // attributes it kept from before a change.
    let drawn = sim.rowFrames().first { $0.rowID == kept.id }.map { $0.minY - Double(sim.viewport.minY) }
    let deviation = (drawn ?? Double(controller.layout.top(of: index) - controller.rulerY)) - kept.offset
    sim.noteDeviation(deviation)
    if abs(deviation) > Double(ContainerSimulation.threshold) {
      sim.record(.anchorMoved, "\(kept.id.rawValue) off by \(ContainerSimulation.format(deviation)) pt; \(sim.state())")
    }
    return kept.id
  }

  /// The row the container keeps by default in `layout`: the restored row while it holds and is in the list
  /// (`compensationReference()`), else R6's pick.
  private func reference(in layout: LayoutSnapshot) -> TimelineRowID? {
    if let restored, layout.offset(of: restored) != nil { return restored }
    return layout.anchor
  }

  /// The change that meets `layout` keeps row `id`: its expected offset is the kept row's plus their distance there.
  private func keep(_ id: TimelineRowID?, in layout: LayoutSnapshot) {
    guard let id else { return lose("no row to keep") }
    guard let current = kept else { return }
    guard let from = layout.offset(of: current.id), let to = layout.offset(of: id) else {
      sim.record(.anchorLost, "\(current.id.rawValue) is not in the list; \(sim.state())")
      lostInFrame = true
      kept = layout.offset(of: id).map { Kept(id: id, offset: $0) }
      return
    }
    kept = Kept(id: id, offset: current.offset + to - from)
  }

  /// No row can be kept in this frame: recorded once per frame.
  private func lose(_ detail: String) {
    guard !lostInFrame else { return }
    lostInFrame = true
    sim.record(.anchorLost, "\(detail); \(sim.state())")
  }
}
