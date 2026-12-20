import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// A scan fill with a gap row clipped at the top stretch's lower edge keeps every row in timeline order through every
/// insertion, from either end, when the page empties the span and the stretches merge, and when the fill is held
/// during a momentum (decision 0002, "Gap load"). A fill changes where a clipped gap row sorts while it stands where it
/// was; the scan row sorts above the lower stretch, which the fill does not move past a shown row, so the posts are
/// placed among rows in order. A newer-end page lands above the gap row and names it as filled, so the post above it
/// stays; an older-end page keeps its lower neighbour and moves the gap row under its next id. The `scanKeyAtTopEdge`
/// mutant sorts the scan row at the top stretch's lower edge, above the gap row standing above it once they merge.
@MainActor
struct HomeScanMergeOrderTests {
  /// One post per second from 1 to `newest`, the saved one at second 100: the newest page `newest`...`newest - 99`,
  /// the span below it down to 601, and the lower stretch 600...1 (500 above the saved post, the saved post and the
  /// 99 below it) with the row that closes the window; the gap `gap` shown from the first tick, the scan reads
  /// answered from the store at once.
  @MainActor
  final class World {
    let store: HomeWindowWorld
    let source: HomeTimelineSource
    let hold = FakeHold()
    private(set) var batches: [TimelineApplyBatch] = []

    init(newest: Int64, gap: ClosedRange<Int64>, mutant: HomeTimelineMutant? = nil) throws {
      let store = HomeWindowWorld()
      store.notes(1...newest)
      let saved = store.store.events(matching: Filter(kinds: [1], since: 100, until: 100))[0]
      let source = HomeTimelineSource(authors: Set(store.authors), mutant: mutant)
      store.watch(source, mutant: mutant)
      let (window, restore) = try HomeStoreReads.restoringWindow(
        store.store, authors: store.authors,
        saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
      store.answer(source)
      source.showGaps([gap])
      source.start(window)
      if let restore { source.restore(restore) }
      source.growthHold = hold
      source.tick(now: 1)
      self.store = store
      self.source = source
      source.addApplyObserver { [weak self] in self?.batches.append($0) }
    }

    /// The rows: a post by its second, a gap row as "gap", the scan row as "scan".
    var labels: [String] {
      source.rowIDs.map { id in
        if id == HomeTimelineSource.scanRowID { return "scan" }
        if HomeGap.lowerBound(of: id) != nil { return "gap" }
        return source.order(id).map { "\($0.createdAt)" } ?? id.rawValue
      }
    }

    /// The lower stretch, and the row that closes the window: the read below the saved post reached its limit.
    static let lower = posts(600, 1) + [HomeTimelineSource.gapRowID.rawValue]

    static func posts(_ upper: Int64, _ lower: Int64) -> [String] {
      stride(from: upper, through: lower, by: -1).map { "\($0)" }
    }

    func gapRow() throws -> TimelineRowID {
      try #require(source.rowIDs.first { HomeGap.lowerBound(of: $0) != nil })
    }

    func post(at second: Int64) -> TimelineRowID {
      HomeTimelineSource.rowID(store.store.events(matching: Filter(kinds: [1], since: second, until: second))[0].id)
    }

    /// Every row sorts after the one above it (the row that closes the window has no key: it is the last).
    func isInOrder() -> Bool {
      let keys = source.rowIDs.compactMap { source.sortKey($0) }
      return zip(keys, keys.dropFirst()).allSatisfy { $0 < $1 }
    }
  }

  /// The rows before the tap: the newest page, the gap row clipped at its lower edge, the scan row, the lower stretch.
  private func expectOpened(_ world: World, newest: Int64) {
    #expect(world.labels == World.posts(newest, newest - 99) + ["gap", "scan"] + World.lower)
    #expect(world.isInOrder())
  }

  /// A page that empties the span merges the stretches: the gap's oldest end (601) lies in the merged stretch, so its
  /// row ends right below the post of its oldest second, the scan row leaves, and every post shows once, in order.
  @Test(arguments: [HomeLoadEnd.newer, .older], [false, true])
  func aMergingFillWithAClippedGapKeepsTheRowsInOrder(end: HomeLoadEnd, held: Bool) throws {
    try expectMergingFill(end: end, held: held, mutant: nil)
  }

  @Test(arguments: [false, true])
  func theTopEdgeMutantPlacesANewerMergingPageOutOfOrder(held: Bool) throws {
    try expectMergingFill(end: .newer, held: held, mutant: .scanKeyAtTopEdge)
  }

  private func expectMergingFill(end: HomeLoadEnd, held: Bool, mutant: HomeTimelineMutant?) throws {
    let world = try World(newest: 730, gap: 601...635, mutant: mutant)
    expectOpened(world, newest: 730)
    let scan = HomeTimelineSource.scanRowID
    let gap = try world.gapRow()
    let reference = end == .newer ? world.post(at: 631) : world.post(at: 600)
    world.hold.decelerating = held
    world.source.tick(now: 2)
    let applied = world.batches.count
    let rows = world.source.rowIDs

    world.source.loadGap(scan, end: end)
    if held {
      for now in 3...5 {
        world.source.tick(now: Double(now))
        #expect(world.source.rowIDs == rows, "a row changed during the momentum")
        guard mutant == nil else { continue }
        #expect(world.isInOrder(), "the rows left timeline order during the momentum")
      }
      world.hold.decelerating = false
    }
    world.source.tick(now: 6)

    guard mutant == nil else {
      #expect(!world.isInOrder(), "the mutant left the rows in order")
      return
    }
    #expect(world.labels == World.posts(730, 601) + ["gap"] + World.lower)
    #expect(world.isInOrder())
    let fills = world.batches.dropFirst(applied).filter { $0.filledGaps.contains(scan) }
    #expect(fills.count == 1)
    let batch = try #require(fills.first)
    #expect(batch.end(of: scan) == end)
    #expect(batch.removedIDs.contains(scan))
    #expect(Set(batch.removedIDs).isDisjoint(with: batch.insertedIDs))
    // The row the list keeps through the batch stays where it stood among the rows that stay.
    #expect(!batch.removedIDs.contains(reference) && !batch.insertedIDs.contains(reference))
    if end == .newer {
      #expect(batch.filledGaps == [scan, gap])
      #expect(try world.gapRow() == gap)
    } else {
      let moved = try world.gapRow()
      #expect(moved != gap && HomeGap.lowerBound(of: moved) == HomeGap.lowerBound(of: gap))
      #expect(batch.filledGaps == [scan, gap, moved])
      #expect(batch.end(of: gap) == .older && batch.end(of: moved) == .older)
    }
    #expect(try world.store.windowProblems(world.source).isEmpty)
  }

  /// A newer-end page that passes the clipped gap's oldest end without emptying the span: the gap row ends at its
  /// oldest end inside the top stretch, the scan row below the page.
  @Test(arguments: [false, true])
  func aNewerFillPastAClippedGapsOldestEndKeepsTheRowsInOrder(held: Bool) throws {
    let world = try World(newest: 830, gap: 640...735)
    expectOpened(world, newest: 830)
    world.hold.decelerating = held
    world.source.tick(now: 2)
    world.source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
    if held {
      for now in 3...5 {
        world.source.tick(now: Double(now))
        #expect(world.isInOrder(), "the rows left timeline order during the momentum")
      }
      world.hold.decelerating = false
    }
    world.source.tick(now: 6)
    #expect(world.labels == World.posts(830, 640) + ["gap"] + World.posts(639, 631) + ["scan"] + World.lower)
    #expect(world.isInOrder())
    #expect(try world.store.windowProblems(world.source).isEmpty)
  }

  /// A post the sync stores in the merged range while the merging fill is held is a late insert; released off screen
  /// in the batch that applies the fill, it lands in its place, above the gap row, not below a row the fill moved.
  @Test(arguments: [HomeLoadEnd.newer, .older])
  func aLateInsertReleasedWithAHeldMergingFillLandsInOrder(end: HomeLoadEnd) throws {
    let world = try World(newest: 730, gap: 601...635)
    world.hold.decelerating = true
    world.source.tick(now: 2)
    world.source.loadGap(HomeTimelineSource.scanRowID, end: end)
    world.source.tick(now: 3)
    let late = HomeWindowWorld.alice.sign(createdAt: 615, kind: 1, content: "arrived during the momentum")
    world.store.insert([late])
    try world.store.deliver([late], to: world.source)
    for now in 4...5 { world.source.tick(now: Double(now)) }
    world.hold.decelerating = false
    world.source.tick(now: 6)
    world.source.tick(now: 7)
    #expect(world.source.index(of: HomeTimelineSource.rowID(late.id)) != nil)
    #expect(world.labels == World.posts(730, 616) + ["615", "615"] + World.posts(614, 601) + ["gap"] + World.lower)
    #expect(world.isInOrder())
    #expect(try world.store.windowProblems(world.source).isEmpty)
  }
}
