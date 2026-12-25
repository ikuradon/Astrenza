import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A reading position saved while the deletion of the post being read waits under R11 (decision 0002, "Reading position
/// and unread badge"). With the post being read and every post below it deleted, the post saved is the one above it,
/// which ends above the ruler where it is now: it is saved at the ruler, where the removal puts it, and a relaunch
/// restores it there, whether the list or the source's first frame comes first. A position saved where none of its post
/// shows is put at the ruler before the first frame, and the list holds and reports that place.
/// The `substituteOffScreen` mutant saves the offset where none of the post shows; the `restoreOffScreen` mutant
/// restores such an offset as it is.
extension EndSpaceTests {
  /// The tall post read 100 pt above the ruler at the end of an open home window, under a short post; it and the posts
  /// below it are deleted and wait on screen. Returns the set-up and the post above the tall one.
  func waitingDeletionSetUp(homeMutant: HomeTimelineMutant? = nil) throws -> (setUp: ClosingSetUp, above: Event) {
    let setUp = try endSetUp(
      postsAbove: true, mutant: nil, fits: { anchor, _ in anchor < -100 },
      placed: { setUp in
        Self.place(setUp, at: -100)
        return true
      }, make: { openSource($0, mutant: homeMutant) })
    let (source, sim) = (setUp.source, setUp.sim)
    let index = try #require(setUp.events.firstIndex { $0.id == setUp.removed[0].id })
    let above = setUp.events[index - 1]
    sim.begin("deleted at the end", moving: false)
    sim.step { source.receive([Fix.deletion(alice, 3_100, of: setUp.removed.map(\.id))]) }
    sim.idle(2)
    #expect(source.index(of: setUp.tall) != nil, "the deletion did not wait while on screen")
    #expect(source.readingAnchor?.rowID == setUp.tall, "the post being read is not the reading position")
    let aboveRow = HomeTimelineSource.rowID(above.id)
    let offset = try #require(sim.offset(of: aboveRow))
    let height = try #require(Self.height(aboveRow, in: sim))
    #expect(offset + height <= 0, "the post above shows: \(sim.state())")
    return (setUp, above)
  }

  /// A relaunch over `events` that restores `saved`.
  func relaunch(
    _ saved: HomeSavedPosition, events: [Event], listFirst: Bool, mutant: CollectionTimelineMutant? = nil,
    homeMutant: HomeTimelineMutant? = nil
  ) throws -> (source: HomeTimelineSource, sim: ContainerSimulation) {
    let post = try #require(events.first { $0.id == saved.post })
    let source = HomeTimelineSource(authors: [alice, bob], mutant: homeMutant)
    source.start(events, cut: false)
    source.restore(HomeRestore(saved: saved, order: HomeOrder(createdAt: post.createdAt, id: post.id)))
    return (source, ContainerSimulation(home: source, mutant: mutant, listFirst: listFirst))
  }

  /// Before the first frame and after it: the restored post at the ruler, on screen, held and reported there, and saved
  /// there again before a touch; with the mutant, the restore misses.
  static func expectRestoredAtTheRuler(
    _ row: TimelineRowID, source: HomeTimelineSource, sim: ContainerSimulation, failing: Bool,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    sim.begin("restored", pinning: row)
    guard !failing else {
      #expect(
        sim.violations.contains { $0.kind == .restoreMissed }, "\(sim.violations.map(\.description))",
        sourceLocation: sourceLocation)
      return
    }
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
    #expect(
      abs((sim.offset(of: row) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())",
      sourceLocation: sourceLocation)
    #expect(sim.visibleRows().contains { $0.rowID == row }, "\(sim.state())", sourceLocation: sourceLocation)
    #expect(
      sim.controller.restoredReference == .init(id: row, offset: 0), "the list holds another place",
      sourceLocation: sourceLocation)
    #expect(
      source.readingAnchor == TimelineAnchor(rowID: row, offset: 0), "the list reports another place",
      sourceLocation: sourceLocation)
    sim.idle(3)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))", sourceLocation: sourceLocation)
    #expect(
      abs((sim.offset(of: row) ?? .nan)) <= ContainerSimulation.geometryNoise, "\(sim.state())",
      sourceLocation: sourceLocation)
    let controller = sim.controller
    #expect(
      sim.collectionView.contentOffset.y <= controller.maximumOffsetY(contentHeight: controller.layout.contentHeight),
      sourceLocation: sourceLocation)
    #expect(sim.collectionView.contentSize.height == controller.layout.contentHeight, sourceLocation: sourceLocation)
    let again = source.savedPosition
    #expect(
      again.map { HomeTimelineSource.rowID($0.post) } == row && again?.offset == 0,
      "saved again before a touch: \(String(describing: again))", sourceLocation: sourceLocation)
  }

  /// The position saved while the deletion waits is the post above at the ruler, and a relaunch restores it there in
  /// both start-up orders. The mutant saves it where none of it shows.
  @Test(arguments: [nil, HomeTimelineMutant.substituteOffScreen])
  func aPositionSavedWhileTheDeletionWaitsIsThePostAboveAtTheRuler(homeMutant: HomeTimelineMutant?) throws {
    let (setUp, above) = try waitingDeletionSetUp(homeMutant: homeMutant)
    let aboveRow = HomeTimelineSource.rowID(above.id)
    let offset: CGFloat
    let saved: HomeSavedPosition
    do {
      defer { setUp.sim.tearDown() }
      offset = try #require(setUp.sim.offset(of: aboveRow))
      saved = try #require(setUp.source.savedPosition)
    }
    #expect(saved.post == above.id)
    guard homeMutant == nil else {
      #expect(abs(saved.offset - Double(offset)) <= Double(ContainerSimulation.geometryNoise), "\(saved.offset)")
      return
    }
    #expect(saved.offset == 0, "saved at \(saved.offset), where the post shows none of itself")
    let removed = Set(setUp.removed.map(\.id))
    for listFirst in [false, true] {
      let relaunched = try relaunch(
        saved, events: setUp.events.filter { !removed.contains($0.id) }, listFirst: listFirst)
      defer { relaunched.sim.tearDown() }
      Self.expectRestoredAtTheRuler(aboveRow, source: relaunched.source, sim: relaunched.sim, failing: false)
    }
  }

  /// A position saved where none of its post shows (the post above, the posts below it deleted) is put at the ruler
  /// before the first frame, in both start-up orders: with no post left below it, where the saved offset would show no
  /// post at all, and with older posts below it, where it would show those and not the saved post.
  @Test(arguments: [false, true], [nil, CollectionTimelineMutant.restoreOffScreen])
  func aPositionSavedOffScreenIsRestoredAtTheRuler(olderPosts: Bool, mutant: CollectionTimelineMutant?) throws {
    let (setUp, above) = try waitingDeletionSetUp(homeMutant: .substituteOffScreen)
    let aboveRow = HomeTimelineSource.rowID(above.id)
    let saved: HomeSavedPosition
    let height: CGFloat
    do {
      defer { setUp.sim.tearDown() }
      saved = try #require(setUp.source.savedPosition)
      height = try #require(Self.height(aboveRow, in: setUp.sim))
    }
    #expect(saved.post == above.id && saved.offset < -Double(height), "the position was saved at \(saved.offset)")
    let removed = Set(setUp.removed.map(\.id))
    let older = olderPosts ? (0..<3).map { Fix.event(alice, 100 - 10 * Int64($0)) } : []
    for listFirst in [false, true] {
      let relaunched = try relaunch(
        saved, events: setUp.events.filter { !removed.contains($0.id) } + older, listFirst: listFirst,
        mutant: mutant)
      defer { relaunched.sim.tearDown() }
      Self.expectRestoredAtTheRuler(
        aboveRow, source: relaunched.source, sim: relaunched.sim, failing: mutant != nil)
      if olderPosts, mutant == nil {
        let shown = relaunched.sim.visibleRows().map(\.rowID)
        #expect(shown.contains(HomeTimelineSource.rowID(older[0].id)), "\(relaunched.sim.state())")
      }
    }
  }
}
