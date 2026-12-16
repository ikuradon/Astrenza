import HomeTimeline
import NostrKit
import ResolverCore
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// One batch's mix of changes around R, the row the container keeps (R6's pick of the layout the batch meets), where
/// the gap sits, and how the list moves when the batch applies.
struct BatchMix: CustomStringConvertible, Sendable {
  enum Change: Int, CaseIterable, Sendable {
    /// The read page of the pinned post's link: a declared, measured growth.
    case growth
    /// The deletion of R's post.
    case anchorRemoval
    /// The deletion of the post directly above the gap row.
    case aboveGapRemoval
    /// Posts of the gap's range, which its running load fills the gap with.
    case gapFill
    /// A post newer than every shown one.
    case topInsert
  }

  /// Where the gap row (and the post directly above it) is: above R, R itself, or below R on screen.
  enum Place: String, CaseIterable, Sendable {
    case above
    case anchor
    case below
  }

  enum Motion: String, CaseIterable, Sendable {
    /// A static phase.
    case rest
    /// A drag frame that keeps the pinned post R6's pick.
    case drag
    /// A drag frame whose scroll takes the growing pinned post past the ruler: R is the next row, or the gap row two
    /// rows below the post with the gap as R, and the container keeps R as the post grows (the growth handoff).
    case dragPast
    /// The same drag frame while the batch deletes the pinned post it took past the ruler (still partly on screen
    /// with the gap above or below R): the post is no longer R, so its deletion is a change above R, not R's.
    case dragPastRemoval
    /// The changes arrive while the list coasts and apply in the batch that releases the hold when it stops.
    case momentum
  }

  let changes: [Change]
  let place: Place
  let motion: Motion

  func has(_ change: Change) -> Bool { changes.contains(change) }

  /// The frame's scroll takes the pinned post past the ruler.
  var passesThePin: Bool { motion == .dragPast || motion == .dragPastRemoval }

  var description: String {
    "\(place.rawValue)/\(motion.rawValue)/[\(changes.map { "\($0)" }.joined(separator: " "))]"
  }

  /// Every mix whose parts mean something together, in a stable order. The drag past the ruler is the growth's
  /// handoff, so it carries the growth; the drag past the ruler that deletes the post it passed carries no growth (a
  /// post that grows is not also deleted). A gap row neither grows nor is deleted by a post's deletion: with the gap as
  /// R only the drag past it grows a post (the one two rows above it), and R is not removed. The growth and R's removal
  /// go together only when R is the row after the growing post.
  static let all: [BatchMix] = Place.allCases.flatMap { place in
    Motion.allCases.flatMap { motion in
      (0..<(1 << Change.allCases.count)).compactMap { bits -> BatchMix? in
        let mix = BatchMix(
          changes: Change.allCases.filter { bits & (1 << $0.rawValue) != 0 }, place: place, motion: motion)
        let growth = mix.has(.growth)
        let past = motion == .dragPast
        if past && !growth { return nil }
        if motion == .dragPastRemoval && growth { return nil }
        if place == .anchor && (mix.has(.anchorRemoval) || (growth && !past)) { return nil }
        if growth && mix.has(.anchorRemoval) && !past { return nil }
        return mix
      }
    }
  }
}

/// One mix run on a fresh list (`GapBatchFixture`): the pinned post placed 10 pt above the ruler (with the gap as R, the
/// gap row 10 pt below it, the post above it partly shown), the changes applied in one batch in the mix's motion, then
/// two still frames.
@MainActor
final class BatchMixRun {
  /// What a run showed: problems setting it up (the mix did not run as stated), the check's violations, and the row it
  /// measured in the batch's frame against the row the container keeps by the rules.
  struct Outcome {
    var problems: [String] = []
    var violations: [SimulationViolation] = []
    var batchFrame = 0
    var judged: TimelineRowID?
    var kept: TimelineRowID?
    /// The rows the check kept in the batch's frame, from the frame's reference to the row it judged.
    var keptInBatchFrame: [TimelineRowID] = []

    /// The check caught the mix in the batch's frame: the rows it kept there include the row the rules keep, and it
    /// found a row it kept there off or gone. That row is the kept row, or one a later change in the frame kept from the
    /// layout the mutant left (an idle frame's measuring ahead keeps R6's pick of it), which carries the same error.
    var caughtOnKeptRow: Bool {
      guard let kept, keptInBatchFrame.contains(kept) else { return false }
      return violations.contains { violation in
        violation.frame == batchFrame && [.anchorMoved, .anchorLost].contains(violation.kind)
          && keptInBatchFrame.contains { violation.detail.hasPrefix($0.rawValue) }
      }
    }
  }

  /// The rows a mix names, from the live list around the gap row.
  private struct Rows {
    let pinned: TimelineRowID
    let anchor: TimelineRowID
    let aboveGap: TimelineRowID
    let gap: TimelineRowID
  }

  static func run(_ mix: BatchMix, mutant: CollectionTimelineMutant?) -> Outcome {
    let run = BatchMixRun(mix, fixture: GapBatchFixture(mutant: mutant))
    defer { run.sim.tearDown() }
    run.perform()
    return run.outcome
  }

  private let mix: BatchMix
  private let fixture: GapBatchFixture
  private var outcome = Outcome()
  private var sim: ContainerSimulation { fixture.sim }

  private init(_ mix: BatchMix, fixture: GapBatchFixture) {
    self.mix = mix
    self.fixture = fixture
  }

  private func perform() {
    let past = mix.passesThePin
    let distances: (pinned: Int, anchor: Int) =
      switch mix.place {
      case .above: past ? (1, 2) : (1, 1)
      case .anchor: past ? (-2, 0) : (0, 0)
      case .below: past ? (-3, -2) : (-2, -2)
      }
    guard let pinned = fixture.row(distances.pinned), let anchor = fixture.row(distances.anchor),
      let aboveGap = fixture.row(-1)
    else { return outcome.problems.append("rows around the gap missing") }
    let rows = Rows(pinned: pinned, anchor: anchor, aboveGap: aboveGap, gap: fixture.gap)
    fixture.place(pinned, at: mix.place == .anchor && !past ? 10 : -10)
    sim.momentum.isTracking = mix.motion == .drag || past
    sim.begin("\(mix)", moving: mix.motion != .rest)
    sim.momentum.isDecelerating = mix.motion == .momentum
    if sim.pinnedRow != pinned { outcome.problems.append("pinned \(sim.pinnedRow?.rawValue ?? "none")") }
    let heightBefore = fixture.height(pinned)
    let rowsBefore = applyInOneBatch(feed(rows), rows)
    outcome.problems += missing(rows)
    if mix.has(.growth), let heightBefore, let after = fixture.height(pinned), abs(after - heightBefore) <= 1 {
      outcome.problems.append("the pinned post did not grow")
    }
    outcome.kept = keptRow(rows, rowsBefore: rowsBefore)
    sim.momentum.isTracking = false
    sim.idle(2)
    outcome.violations = sim.violations
  }

  /// What the source receives for the mix's changes.
  private func feed(_ rows: Rows) -> () -> Void {
    let source = fixture.source
    let deleted = [
      mix.has(.anchorRemoval) ? rows.anchor : nil, mix.has(.aboveGapRemoval) ? rows.aboveGap : nil,
      mix.motion == .dragPastRemoval ? rows.pinned : nil,
    ]
    .compactMap { $0 }
    let deletedPosts = deleted.compactMap(fixture.post)
    if deletedPosts.count != deleted.count { outcome.problems.append("a removed row is no post") }
    var events = deletedPosts.isEmpty ? [] : [GapBatchFixture.deletion(of: deletedPosts)]
    if mix.has(.topInsert) { events.append(GapBatchFixture.topPost) }
    if mix.has(.gapFill) { events += GapBatchFixture.fill }
    var resolved: [ResolveResult] = []
    if mix.has(.growth) {
      if let post = fixture.post(rows.pinned) {
        resolved.append(GapBatchFixture.page(of: post))
      } else {
        outcome.problems.append("the pinned row is no post")
      }
    }
    return {
      if !events.isEmpty { source.receive(events) }
      if !resolved.isEmpty { source.receive(resolved: resolved) }
    }
  }

  /// Steps the mix's motion: the changes apply in one batch, in a frame that shows what waits (the pill's tap), whose
  /// number and judged row the outcome keeps. Returns the rows before that frame.
  private func applyInOneBatch(_ feed: @escaping () -> Void, _ rows: Rows) -> [TimelineRowID] {
    switch mix.motion {
    case .rest:
      return batchFrame(scroll: 0, feed)
    case .drag:
      sim.step(scroll: 2)
      sim.step(scroll: 2)
      return batchFrame(scroll: 3, feed)
    case .dragPast, .dragPastRemoval:
      let offset = sim.offset(of: rows.pinned) ?? 0
      let height = fixture.height(rows.pinned) ?? 0
      // The pinned post 30 % visible; with the gap as R, past the post above the gap too, 40 % of it visible.
      let scroll =
        mix.place == .anchor
        ? offset + height + 0.6 * (fixture.height(rows.aboveGap) ?? 0) : offset + 0.7 * height
      return batchFrame(scroll: scroll.rounded(), feed)
    case .momentum:
      sim.step(scroll: 1)
      sim.step(scroll: 1, before: feed)
      sim.step(scroll: 1)
      sim.step(scroll: 1)
      sim.momentum.isDecelerating = false
      return batchFrame(scroll: 0) {}
    }
  }

  private func batchFrame(scroll: CGFloat, _ feed: () -> Void) -> [TimelineRowID] {
    let rowsBefore = sim.controller.ids
    sim.step(scroll: scroll, userAction: true) {
      feed()
      fixture.source.showWaitingChanges()
    }
    outcome.batchFrame = sim.frame
    outcome.judged = sim.judgedRow
    outcome.keptInBatchFrame = sim.rowsKeptInFrame
    return rowsBefore
  }

  /// The mix's changes (and the motion's deletion of the pinned post) that no one batch of the batch's frame carried.
  private func missing(_ rows: Rows) -> [String] {
    let removesThePin = mix.motion == .dragPastRemoval
    guard !mix.changes.isEmpty || removesThePin else { return [] }
    let top = HomeTimelineSource.rowID(GapBatchFixture.topPost.id)
    let carries: [(BatchMix.Change, (TimelineApplyBatch) -> Bool)] = [
      (.growth, { $0.heightChanges.keys.contains(rows.pinned) }),
      (.anchorRemoval, { $0.removedIDs.contains(rows.anchor) }),
      (.aboveGapRemoval, { $0.removedIDs.contains(rows.aboveGap) }),
      (.gapFill, { $0.filledGaps.contains(rows.gap) }),
      (.topInsert, { $0.insertedIDs.contains(top) }),
    ]
    var wanted = carries.filter { mix.has($0.0) }.map { ("\($0.0)", $0.1) }
    if removesThePin { wanted.append(("pinnedRemoval", { $0.removedIDs.contains(rows.pinned) })) }
    if sim.frameBatches.contains(where: { batch in wanted.allSatisfy { $0.1(batch) } }) { return [] }
    let landed = wanted.filter { change in sim.frameBatches.contains { change.1($0) } }.map { "\($0.0)" }
    return ["not in one batch: \(sim.frameBatches.count) batches, landed \(landed)"]
  }

  /// The row the container keeps by the rules (decision 0002), from the rows before the batch: R; when the batch
  /// removes R, the next row below it that the batch keeps ("Removed anchor"); when R is the gap row the batch fills,
  /// the nearest row above it that the batch keeps ("Gap load").
  private func keptRow(_ rows: Rows, rowsBefore: [TimelineRowID]) -> TimelineRowID? {
    var removed = Set<TimelineRowID>()
    if mix.has(.anchorRemoval) { removed.insert(rows.anchor) }
    if mix.has(.aboveGapRemoval) { removed.insert(rows.aboveGap) }
    if mix.motion == .dragPastRemoval { removed.insert(rows.pinned) }
    guard let index = rowsBefore.firstIndex(of: rows.anchor) else { return nil }
    if removed.contains(rows.anchor) { return rowsBefore[(index + 1)...].first { !removed.contains($0) } }
    if rows.anchor == rows.gap && mix.has(.gapFill) { return rowsBefore[..<index].last { !removed.contains($0) } }
    return rows.anchor
  }
}
