import HomeTimeline
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The anchor check's rule (TL-1 b), judged once per frame. Before the frame the reference R is the row the container
/// keeps: the restored row while a relaunch restore holds, else R6's pick (`AnchorPicker.topAnchor`) of the layout, as
/// `currentReference()` picks it. Every change the container makes keeps one row in place, picked from the layout that
/// change meets the way the container picks it: a measurement keeps the reference (the row a structural batch held, the
/// restored row, else R6's pick); a batch keeps R6's pick, or, when it fills that gap row, the nearest row above it the
/// batch keeps, or, when it is the fill of the list's live tap token alone (the upper-half exception: labelled with the
/// token, from the older end, no declared height change, no scroll request), the tapped row's lower neighbour when that
/// is at least partly on screen, or, when it removes that row, the next row below it the batch keeps (else above) at the removed row's
/// top, unless no post is left below it or the rows left there would all end at or above the ruler
/// (`survivorOfRemoval`); a restore puts its row at its saved offset, or a relaunch restore whose row would show none
/// of itself there at the ruler. Every change, and a change of the bars' inset, is then checked against the layout it
/// left (`keepAPostOnScreen`): where every post would end at or above the ruler with the kept row where UIKit places it on
/// the pixel grid, the last post takes it. The user's scroll and a batch's scroll requests move the kept row by the commanded distance. The restore's hold (`RestoreHold`) is followed from the requests and the user's actions
/// across phases, and a landing, by whichever path the container lands it, puts its row at its requested offset. From
/// change to change the expected offset passes to the next kept row through the distance between the two rows in the
/// layout that change meets, so whatever moved a row in between stays in the difference.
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
  /// The restore the container holds.
  private let hold: RestoreHold
  /// The restored row while a relaunch restore holds it.
  private var restored: TimelineRowID? { hold.row }
  /// The layout and the height cache's key the last change met: a measurement that meets the same layout with the same
  /// key, the reference unchanged since, belongs to that change. A new key is a new measurement pass (a type size or
  /// width rebuild), and a change of the reference (a landing, a touch) makes the next measurement a new change too.
  private var lastLayout: LayoutSnapshot?
  private var lastKey: RowHeightCache.Key?
  /// While a batch applies: the row its measurements keep (the batch's kept row after a structural batch without
  /// scroll requests, as `ensureMeasured(holding:)`).
  private var heldByBatch: TimelineRowID?
  /// While a batch applies: the layout it met. Its own measurements (the heights it fits before it commits them) meet
  /// that layout and belong to it, with the reference it took, whatever else changed since.
  private var batchLayout: LayoutSnapshot?
  /// The batch has a scroll request: the hold ends once the batch measured its rows and scrolled, as the container
  /// ends it after compensating them (`applyScrollRequests`), so its measurements keep the reference it took before.
  private var endsHoldAfterItsMeasurements = false
  /// Whether the frame already recorded that no row could be kept.
  private var lostInFrame = false
  /// A change (a batch or a measurement) met the layout in this frame.
  private var changedInFrame = false
  /// The bars' inset when the frame began: a change of it moves the ruler, and the container keeps its reference from
  /// the new ruler.
  private var insetsInFrame: UIEdgeInsets?
  /// Batches that removed the row they would have kept, so that a surviving row took its place.
  private(set) var anchorRemovals = 0
  /// Batches that filled the gap row they would have kept, so that the row above it was kept.
  private(set) var gapAnchorHolds = 0
  /// Batches that filled the load row they would have kept from its older end, so that the row below it was kept.
  private(set) var olderEndHolds = 0
  /// Batches that applied the fill of the list's live tap token alone, so that the tapped row's lower neighbour was
  /// kept (the upper-half exception).
  private(set) var exceptionHolds = 0
  /// Frames that ended on another row than they began with.
  private(set) var handoffs = 0

  init(_ sim: ContainerSimulation, hold: RestoreHold) {
    self.sim = sim
    self.hold = hold
  }

  /// A phase starts: the row kept is the container's reference where it is now (the restored row while the restore
  /// holds, else R6's pick).
  func begin() {
    hold.resolve()
    let layout = LayoutSnapshot(controller: controller)
    lastLayout = nil
    heldByBatch = nil
    batchLayout = nil
    endsHoldAfterItsMeasurements = false
    kept = reference(in: layout).flatMap { id in layout.offset(of: id).map { Kept(id: id, offset: $0) } }
  }

  /// Before the frame: R and where it must be.
  func beginFrame() {
    hold.resolve()
    lostInFrame = false
    changedInFrame = false
    keptInFrame = kept.map { [$0.id] } ?? []
    let layout = LayoutSnapshot(controller: controller)
    lastLayout = layout
    insetsInFrame = layout.insets
    if kept == nil {
      kept = layout.anchor.flatMap { id in layout.offset(of: id).map { Kept(id: id, offset: $0) } }
    }
    keep(reference(in: layout), in: layout)
    reference = kept?.id
  }

  /// The user's scroll: the content moves up by `points`.
  func scroll(by points: CGFloat) {
    kept?.offset -= Double(points)
  }

  /// A restore landed (`landed`: its row is at its requested offset now, or at the ruler for a relaunch restore whose
  /// row would show none of itself there, and the placement shows a post) or the hold ended (`nil`): the container's
  /// reference changed, so the next measurement starts a new change.
  func restoreChanged(landed: TimelineAnchor?) {
    lastLayout = nil
    guard let landed else { return }
    let layout = LayoutSnapshot(controller: controller)
    let offset = Double(landed.offset)
    let shows = hold.row != landed.rowID || layout.shows(landed.rowID, at: offset)
    kept = Kept(id: landed.rowID, offset: shows ? offset : 0)
    keepAPostOnScreen(in: layout)
  }

  /// The container is about to measure a row with the height cache's `key`: the first measurement of a pass in a
  /// layout starts a change that keeps the reference in place (`ensureMeasured`, `measureAhead`, a type size or width
  /// rebuild).
  func willMeasure(key: RowHeightCache.Key) {
    hold.resolve()
    let layout = LayoutSnapshot(controller: controller)
    if let batchLayout, layout.isSameLayout(as: batchLayout) { return }
    if endsHoldAfterItsMeasurements {
      endsHoldAfterItsMeasurements = false
      hold.end()
    }
    guard !layout.isSameLayout(as: lastLayout) || key != lastKey else { return }
    lastLayout = layout
    lastKey = key
    changedInFrame = true
    keep(heldByBatch ?? reference(in: layout), in: layout)
  }

  /// A batch is about to apply to `layout`'s rows: the row it keeps, by the container's rules (decision 0002, "Removed
  /// anchor", "Gap load"), and the commanded motion of its scroll requests. A removal of the restored row ends the
  /// hold once the batch picked its reference; a scroll request ends it after the batch's measurements.
  func batchWillApply(_ applied: TimelineApplyBatch) {
    hold.resolve()
    changedInFrame = true
    let layout = LayoutSnapshot(controller: controller)
    let removed = Set(applied.removedIDs)
    let filled = Set(applied.filledGaps)
    let base = reference(in: layout)
    if let base, filled.contains(base), applied.end(of: base) == .older,
      let below = layout.nearestRow(to: base, below: true, skipping: removed.union(filled))
    {
      olderEndHolds += 1
      keep(below, in: layout)
    } else if let below = upperHalfException(applied, removed: removed.union(filled), in: layout) {
      exceptionHolds += 1
      keep(below, in: layout)
    } else if let base, filled.contains(base),
      let above = layout.nearestRow(to: base, below: false, skipping: removed.union(filled))
    {
      gapAnchorHolds += 1
      keep(above, in: layout)
    } else if let base, removed.contains(base) {
      keep(base, in: layout)
      if let offset = kept?.offset, let survivor = survivorOfRemoval(base, at: offset, removed: removed, in: layout) {
        anchorRemovals += 1
        kept = survivor
      } else {
        lose("no row survives the removal of \(base.rawValue)")
      }
    } else {
      keep(base, in: layout)
    }
    if !applied.scrollRequests.isEmpty { kept?.offset -= Double(applied.scrollDelta) }
    hold.end(removing: applied.removedIDs)
    endsHoldAfterItsMeasurements = !applied.scrollRequests.isEmpty
    batchLayout = layout
    lastLayout = layout
    let structural = !applied.insertedIDs.isEmpty || !applied.removedIDs.isEmpty
    heldByBatch = structural && applied.scrollRequests.isEmpty ? kept?.id : nil
  }

  /// Decision 0002, "Gap load, Anchoring": the tapped row's lower neighbour when the batch is the fill of the list's live
  /// tap token alone, from the older end, and that neighbour shows at least partly between the ruler and the bottom
  /// inset, unless unread posts lie on both sides of it (`unreadOnBothSides(of:skipping:in:)`). Whether the token is live is the
  /// container's (`tapToken`): the exception's own tests judge when it ends.
  private func upperHalfException(
    _ applied: TimelineApplyBatch, removed: Set<TimelineRowID>, in layout: LayoutSnapshot
  ) -> TimelineRowID? {
    guard let token = applied.tapToken, let row = applied.tapTokenRow, controller.tapToken?.id == token,
      controller.tapToken?.rowID == row, applied.filledGaps.contains(row), applied.end(of: row) == .older,
      applied.heightChanges.isEmpty, applied.scrollRequests.isEmpty,
      let below = layout.nearestRow(to: row, below: true, skipping: removed),
      let offset = layout.offset(of: below), let frame = layout.frame(of: below),
      !unreadOnBothSides(of: below, skipping: removed, in: layout)
    else { return nil }
    let visible = Double(layout.bounds.height - layout.insets.top - layout.insets.bottom)
    let shown = min(offset + Double(frame.height), visible) - max(offset, 0)
    return shown > ProbeViewport.visibilityTolerance ? below : nil
  }

  /// The post at or next below `row` lies strictly inside the home source's unread range: judged from the range itself,
  /// not by the source's own answer (`unreadOnBothSides(keeping:)`), so a list or a source that breaks the rule is seen.
  private func unreadOnBothSides(
    of row: TimelineRowID, skipping removed: Set<TimelineRowID>, in layout: LayoutSnapshot
  ) -> Bool {
    guard let home = controller.source as? HomeTimelineSource, let range = home.unread.range else { return false }
    let below = [row] + layout.rows(from: row, below: true, skipping: removed)
    guard let post = below.lazy.compactMap({ home.order($0) }).first else { return false }
    return range.upper < post && post < range.lower
  }

  /// Decision 0002, "Removed anchor": the row that takes the place of `base`, removed at `offset` from the ruler, and
  /// where. "At or above the ruler" allows the picker's tolerance.
  /// - No post left below, and the nearest post above would end at or above the ruler where the rows stand after the
  ///   removal (the rows between it and the removed row above the rows left below, or with none left the nearest of
  ///   them at the removed row's top): that post at the ruler. With no post above, the first row left below at the
  ///   ruler when the removed row's top is at or above it.
  /// - Else the next row left below, at the removed row's top; when every row left below would end at or above the
  ///   ruler there, the nearest post above at the ruler, else the first row below at the ruler; when the rows left
  ///   would reach below the ruler but none of the posts left would, the post left nearest the ruler at the ruler.
  /// - With no row left below, the nearest row above at the removed row's top, or at the ruler when it would end at or
  ///   above the ruler there.
  private func survivorOfRemoval(
    _ base: TimelineRowID, at offset: Double, removed: Set<TimelineRowID>, in layout: LayoutSnapshot
  ) -> Kept? {
    let tolerance = ProbeViewport.visibilityTolerance
    let height = { (id: TimelineRowID) in Double(layout.frame(of: id)?.height ?? 0) }
    let below = layout.rows(from: base, below: true, skipping: removed)
    let above = layout.rows(from: base, below: false, skipping: removed)
    let post = above.first(where: isPost)
    if !below.contains(where: isPost) {
      if let post {
        let between = Array(above.prefix { $0 != post }.reversed())
        let staying = below.isEmpty ? between.dropLast() : between[...]
        let end = offset - staying.map(height).reduce(0, +)
        if !below.isEmpty || !between.isEmpty, end <= tolerance { return Kept(id: post, offset: 0) }
      } else if let first = below.first, offset <= tolerance {
        return Kept(id: first, offset: 0)
      }
    }
    if let first = below.first {
      if offset + below.map(height).reduce(0, +) <= tolerance { return Kept(id: post ?? first, offset: 0) }
      var end = offset
      var nearest: TimelineRowID?
      for row in below {
        end += height(row)
        guard isPost(row) else { continue }
        guard end <= tolerance else { return Kept(id: first, offset: offset) }
        nearest = row
      }
      return nearest.map { Kept(id: $0, offset: 0) } ?? Kept(id: first, offset: offset)
    }
    guard let row = above.first else { return nil }
    return Kept(id: row, offset: offset + height(row) <= tolerance ? 0 : offset)
  }

  /// The batch applied: its placement is checked against the heights it measured.
  func batchDidApply() {
    if endsHoldAfterItsMeasurements {
      endsHoldAfterItsMeasurements = false
      hold.end(resolvingFirst: false)
    }
    hold.resolve()
    heldByBatch = nil
    batchLayout = nil
    keepAPostOnScreen(in: LayoutSnapshot(controller: controller))
  }

  /// Decision 0002, "End of a list": no change leaves a placement with no post on screen. When every post would end at
  /// or above the ruler (the picker's tolerance allowed) with the kept row where UIKit places it (its expected offset on
  /// the pixel grid), the last post must be at the ruler; a restore the container holds moves with it. Judged in the
  /// layout the change left, so a height the change measured counts: a survivor that shrinks in the batch removing the
  /// rows below it, or later; and with the bars' inset it left, so a post less than half a pixel on screen counts as off
  /// it.
  private func keepAPostOnScreen(in layout: LayoutSnapshot) {
    guard let current = kept, let from = layout.frame(of: current.id), let last = layout.lastRow(where: isPost),
      let frame = layout.frame(of: last)
    else { return }
    let placed = layout.placedOffset(of: current.id, at: current.offset)
    guard placed + Double(frame.maxY - from.minY) <= ProbeViewport.visibilityTolerance else { return }
    if hold.row == current.id { hold.moved(to: last) }
    kept = Kept(id: last, offset: 0)
  }

  private func isPost(_ id: TimelineRowID) -> Bool { controller.source.row(id)?.content.isPost == true }

  /// At the end of the frame: the last kept row against where it must be. Returns the row judged.
  func judge() -> TimelineRowID? {
    hold.resolve()
    // A measurement has no end the check sees, nor has a change of the bars' inset: their placement is checked at the
    // end of the frame.
    let layout = LayoutSnapshot(controller: controller)
    if changedInFrame || layout.insets != insetsInFrame { keepAPostOnScreen(in: layout) }
    // Judged here as well as at its landing: a request that never lands tells the source nothing, and its row is due at
    // its offset in the frame it is in the list (the container lands it in that frame's layout pass).
    if let request = sim.source.pendingRestore, controller.indexByID[request.rowID] != nil {
      sim.record(
        .restoreMissed, "\(request.rowID.rawValue) is in the list and its restore did not land; \(sim.state())")
    }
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
