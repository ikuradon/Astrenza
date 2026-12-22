import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Only the post being read is removed at the end of a list, and the posts left below it end above the ruler at its
/// top while the closing row below them would still show (decision 0002, "Removed anchor"): the post left nearest the
/// ruler takes it. A list at its end reaches this only with end space below it, so the posts below the ones left go
/// first.
extension EndSpaceTests {
  /// The tall post being read with its first `kept` short posts left below it, then the closing row; the posts below
  /// those are removed first (end space keeps the place), and the tall post's top is placed at `offset(keptHeight)`.
  func postsLeftSetUp(
    _ shape: ClosingList, kept: Int, mutant: CollectionTimelineMutant?, offset: (_ keptHeight: CGFloat) -> CGFloat
  ) throws -> (setUp: ClosingSetUp, kept: [TimelineRowID]) {
    var keptIDs: [TimelineRowID] = []
    var target: CGFloat = 0
    // By the heights the rows have in the list, so the test does not depend on how tall a short post is.
    let setUp = try endSetUp(
      postsAbove: true, mutant: mutant, fits: { _, _ in true },
      placed: { setUp in
        guard setUp.removed.count > kept + 1, let end = setUp.sim.controller.currentReference() else { return false }
        keptIDs = setUp.removed.dropFirst().prefix(kept).map { HomeTimelineSource.rowID($0.id) }
        let heights = keptIDs.compactMap { Self.height($0, in: setUp.sim) }
        // Where the list ends up to 15 pt before the offset asked for, its end is as good: the same posts end above the
        // ruler, by a little less.
        let asked = offset(heights.reduce(CGFloat(0), +))
        target = max(asked, end.offset)
        return heights.count == kept && target < asked + 15
      }, make: { closingSource(shape, events: $0) })
    let sim = setUp.sim
    Self.place(setUp, at: target)
    Self.deleteAndShow(setUp, alice: alice, events: Array(setUp.removed.dropFirst(kept + 1)))
    sim.idle(3)
    let anchor = sim.controller.currentReference()
    #expect(anchor?.id == setUp.tall && abs((anchor?.offset ?? .nan) - target) < 1e-9, "\(sim.state())")
    #expect(sim.controller.layout.endSpace > 0, "no end space under the posts left: \(sim.state())")
    return (setUp, keptIDs)
  }

  /// One or two posts left below the post being read end above the ruler at its top, 13 to 28 pt for the last of them, and
  /// the closing row would show alone: the post left nearest the ruler takes it, the closing row below it. The
  /// `postBelowAboveScreen` mutant leaves the first post left at the removed post's top, off screen.
  @Test(arguments: ClosingList.allCases, [1, 2])
  func onlyThePostBeingReadRemovedThePostLeftNearestTheRulerTakesIt(shape: ClosingList, kept: Int) throws {
    for mutant in [nil, CollectionTimelineMutant.postBelowAboveScreen] {
      let (setUp, left) = try postsLeftSetUp(shape, kept: kept, mutant: mutant) { -$0 - 28 }
      let (source, sim) = (setUp.source, setUp.sim)
      defer { sim.tearDown() }
      let closing = try #require(source.rowIDs.last)
      let nearest = try #require(left.last)
      Self.deleteAndShow(setUp, alice: alice, events: [setUp.removed[0]])
      #expect(source.rowIDs.suffix(kept + 1) == left + [closing], "\(source.rowIDs.suffix(4).map(\.rawValue))")
      Self.expectPostAboveAtTheRuler(nearest, below: closing, in: sim, mutant: mutant)
    }
  }

  /// Unchanged where a post left reaches below the ruler: two posts left (short posts of one height), the first ending
  /// 20 pt above the ruler at the removed post's top and the second below it, so the first takes the removed post's
  /// top and nothing else moves.
  @Test(arguments: ClosingList.allCases)
  func onlyThePostBeingReadRemovedAPostLeftReachingBelowTheRulerTakesItsPlace(shape: ClosingList) throws {
    let (setUp, left) = try postsLeftSetUp(shape, kept: 2, mutant: nil) { -$0 / 2 - 20 }
    let (source, sim) = (setUp.source, setUp.sim)
    defer { sim.tearDown() }
    let first = try #require(left.first)
    let offset = try #require(sim.controller.currentReference()).offset
    #expect(Self.height(first, in: sim) == Self.height(left[1], in: sim), "the posts left differ in height")
    let closing = try #require(source.rowIDs.last)
    Self.deleteAndShow(setUp, alice: alice, events: [setUp.removed[0]])
    #expect(source.rowIDs.suffix(3) == left + [closing], "\(source.rowIDs.suffix(4).map(\.rawValue))")
    #expect(sim.anchorRemovals == 1, "the anchored row was not removed")
    #expect(abs((sim.offset(of: first) ?? .nan) - offset) <= ContainerSimulation.geometryNoise, "\(sim.state())")
    #expect(sim.visibleRows().contains { $0.rowID == left[1] }, "the second post left is off screen")
    sim.idle(3)
    Self.expectKept(.init(id: first, offset: offset), in: sim, mutant: nil)
  }
}
