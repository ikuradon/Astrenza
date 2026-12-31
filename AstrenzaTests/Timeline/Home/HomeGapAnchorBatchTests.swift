import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The anchored gap row's rule in the container (decision 0002, "Gap load"): the row kept in place instead of the gap
/// row is the nearest one above it that stays in the batch, and every gap row a batch fills counts.
@MainActor
struct HomeGapAnchorBatchTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  /// Two missing ranges: posts 3000 down to 2610, then 2000 down to 1810, then 1000 down to 810.
  let newer: ClosedRange<Int64> = 2_001...2_600
  let older: ClosedRange<Int64> = 1_001...1_800

  private var page: [Event] {
    (0..<40).map { Fix.event(alice, 3_000 - 10 * Int64($0)) }
      + (0..<20).map { Fix.event(alice, 2_000 - 10 * Int64($0)) }
      + (0..<20).map { Fix.event(alice, 1_000 - 10 * Int64($0)) }
  }

  private func row(_ gap: ClosedRange<Int64>) -> TimelineRowID { HomeGap.rowID(lowerBound: gap.lowerBound) }

  private func start(_ gaps: [ClosedRange<Int64>], page: [Event]? = nil) -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: [alice, bob])
    source.gapLoadRequested = { _, _, _ in }
    source.showGaps(gaps)
    source.start(page ?? self.page, cut: false)
    source.tick(now: 1)
    return source
  }

  /// Scrolls until gap row `id` is the row at the ruler, its top 10 pt below it (the post above only partly shown).
  private func anchor(_ id: TimelineRowID, in sim: ContainerSimulation) throws {
    sim.beginSetup("scroll")
    for _ in 0..<20 {
      let index = try #require(sim.controller.indexByID[id])
      let delta = (sim.controller.layout.top(of: index) - 10 - sim.controller.rulerY).rounded()
      if abs(delta) < 1 { break }
      sim.step(scroll: delta)
    }
  }

  /// The post above the anchored gap row is deleted in the batch that brings the load's posts and a new top post: the
  /// row above it keeps its place (the top post is compensated), instead of no row being kept.
  @Test func theRowKeptAboveAnAnchoredGapSkipsARowTheBatchRemoves() throws {
    let source = start([newer])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    let gap = row(newer)
    try anchor(gap, in: sim)
    let index = try #require(source.index(of: gap))
    let deleted = page[index - 1]
    let survivor = source.rowIDs[index - 2]
    #expect(source.rowIDs[index - 1] == HomeTimelineSource.rowID(deleted.id))
    let before = try #require(sim.offset(of: survivor))
    sim.begin("gap load", moving: false)
    sim.step { source.loadGap(gap) }
    sim.step {
      source.receive([
        Fix.deletion(alice, 3_100, of: [deleted.id]), Fix.event(bob, 3_200), Fix.event(bob, 2_500),
        Fix.event(bob, 2_400),
      ])
      // Shown at once, as the pill's request shows what waits: the deletion applies in the same batch.
      source.showWaitingChanges()
    }
    sim.step()
    #expect(source.index(of: HomeTimelineSource.rowID(deleted.id)) == nil)
    #expect(source.index(of: HomeTimelineSource.rowID(Fix.event(bob, 3_200).id)) == 0)
    let after = try #require(sim.offset(of: survivor))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "the row above moved \(after - before) pt")
  }

  /// Both gaps load and their posts arrive in one tick: whichever gap row is anchored, the post above it stays.
  @Test(arguments: [false, true])
  func twoGapsFilledInOneTickKeepThePostAboveTheAnchoredOne(anchorOlder: Bool) throws {
    let source = start([newer, older])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    let gap = row(anchorOlder ? older : newer)
    try anchor(gap, in: sim)
    let above = source.rowIDs[try #require(source.index(of: gap)) - 1]
    let before = try #require(sim.offset(of: above))
    sim.begin("gap load", moving: false)
    sim.step {
      source.loadGap(row(newer))
      source.loadGap(row(older))
    }
    sim.step { source.receive([Fix.event(bob, 2_500), Fix.event(bob, 2_400), Fix.event(bob, 1_500)]) }
    sim.step()
    #expect(source.index(of: HomeTimelineSource.rowID(Fix.event(bob, 1_500).id)) != nil)
    let after = try #require(sim.offset(of: above))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "the post above moved \(after - before) pt")
  }

  /// Two gap rows next to each other (no post between them) fill in one tick with the lower one anchored: the row kept
  /// is the post above both, not the other gap row, which the posts loaded above it push down.
  @Test func theRowKeptAboveAnAnchoredGapSkipsAnotherGapRowTheBatchFills() throws {
    let upper: ClosedRange<Int64> = 2_001...2_600
    let lower: ClosedRange<Int64> = 1_991...2_000
    let page =
      (0..<40).map { Fix.event(alice, 3_000 - 10 * Int64($0)) }
      + (0..<20).map { Fix.event(alice, 1_990 - 10 * Int64($0)) }
    let source = start([upper, lower], page: page)
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    let gap = row(lower)
    let index = try #require(source.index(of: gap))
    #expect(source.rowIDs[index - 1] == row(upper), "the gap rows are next to each other")
    try anchor(gap, in: sim)
    let above = source.rowIDs[index - 2]
    let before = try #require(sim.offset(of: above))
    sim.begin("gap load", moving: false)
    sim.step {
      source.loadGap(row(upper))
      source.loadGap(gap)
    }
    sim.step { source.receive([Fix.event(bob, 2_500), Fix.event(bob, 2_400), Fix.event(bob, 1_995)]) }
    sim.step()
    #expect(source.index(of: HomeTimelineSource.rowID(Fix.event(bob, 1_995).id)) != nil)
    let after = try #require(sim.offset(of: above))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "the post above moved \(after - before) pt")
  }

  /// Back after hours, at the post read last: the gap begins a minute before the app left, below that post. Its row goes
  /// in right above the post, which stays.
  @Test func theRowOfAnAbsenceGoesInRightAboveThePostReadLast() throws {
    let source = start([], page: (0..<40).map { Fix.event(alice, 1_000 - 10 * Int64($0)) })
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    let read = try #require(source.rowIDs.first)
    let before = try #require(sim.offset(of: read))
    let missed: ClosedRange<Int64> = 941...2_600
    sim.begin("back", moving: false)
    sim.step {
      source.receive((0..<40).map { Fix.event(alice, 3_000 - 10 * Int64($0)) })
      source.showGaps([missed], jumps: [TimeAway(1_002...3_000)])
    }
    sim.idle(3)
    let index = try #require(source.index(of: read))
    #expect(source.rowIDs[index - 1] == row(missed))
    #expect(index == 41, "the new posts stand above it")
    let moved = try #require(sim.offset(of: read)) - before
    #expect(abs(moved) <= ContainerSimulation.threshold, "the post read last moved \(moved) pt")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The gap row's oldest end moves without a load (the sync reports 1500...1800 for the row of 1001...1800): on screen
  /// the row stays, and so do the posts above and below it. Scrolled away, the row of the gap left takes its place and
  /// the post being read stays.
  @Test func aGapRowReplacedWithoutALoadWaitsUntilItIsOffScreen() throws {
    let source = start([older])
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    let gap = row(older)
    try anchor(gap, in: sim)
    let index = try #require(source.index(of: gap))
    let around = [source.rowIDs[index - 1], source.rowIDs[index + 1]]
    let before = try around.map { try #require(sim.offset(of: $0)) }
    let left: ClosedRange<Int64> = 1_500...1_800
    sim.begin("gap replaced", moving: false)
    sim.step { source.showGaps([left]) }
    sim.step()
    #expect(source.index(of: gap) == index)
    for (row, offset) in zip(around, before) {
      let moved = try #require(sim.offset(of: row)) - offset
      #expect(abs(moved) <= ContainerSimulation.geometryNoise, "\(row.rawValue) moved \(moved) pt")
    }
    sim.begin("scrolled away", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<10 { sim.step(scroll: 40) }
    sim.momentum.isTracking = false
    sim.idle(3)
    #expect(source.index(of: gap) == nil && source.index(of: row(left)) != nil)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }
}
