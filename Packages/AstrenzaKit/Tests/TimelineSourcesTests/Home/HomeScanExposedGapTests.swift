import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// A gap the sync reports entirely inside the span has no row (it overlaps no loaded stretch). A scan fill whose page
/// covers it makes it overlap a stretch: its row is part of what the tap brought, so it lands in the fill's batch,
/// named as filled from the fill's end, also when the fill was held during a momentum, and not as a late insert that
/// waits under R11 while its place is on screen (decision 0002, "Gaps"). The `scanExposedGapsLate` mutant leaves it
/// to R11.
@MainActor
struct HomeScanExposedGapTests {
  /// 1,050 posts, the saved one at second 200: the newest page 1050...951, the span 950...701, the lower stretch
  /// 700...201 and the saved post with 99 below it (200...101).
  private static let world: HomeWindowWorld = {
    let world = HomeWindowWorld()
    world.notes(1...1_050)
    return world
  }()

  private func post(at second: Int64) -> TimelineRowID {
    HomeTimelineSource.rowID(Self.world.store.events(matching: Filter(kinds: [1], since: second, until: second))[0].id)
  }

  /// A newer-end page (950...851) covers the gap 940...945, an older-end page (800...701) the gap 705...710; every late
  /// change's place is on screen.
  @Test(arguments: [HomeLoadEnd.newer, .older], [false, true])
  func aGapTheFillsPageCoversLandsInTheFillsBatch(end: HomeLoadEnd, held: Bool) throws {
    try expectExposedGap(end: end, held: held, mutant: nil)
  }

  @Test(arguments: [HomeLoadEnd.newer, .older])
  func theLateMutantLeavesTheCoveredGapWaiting(end: HomeLoadEnd) throws {
    try expectExposedGap(end: end, held: false, mutant: .scanExposedGapsLate)
  }

  private func expectExposedGap(end: HomeLoadEnd, held: Bool, mutant: HomeTimelineMutant?) throws {
    let world = Self.world
    let range: ClosedRange<Int64> = end == .newer ? 940...945 : 705...710
    let saved = world.store.events(matching: Filter(kinds: [1], since: 200, until: 200))[0]
    let source = HomeTimelineSource(authors: Set(world.authors), mutant: mutant)
    _ = TimelineOrderWatch(source, recordsIssues: mutant == nil)
    let (window, restore) = try HomeStoreReads.restoringWindow(
      world.store, authors: world.authors,
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
    world.answer(source)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.start(window)
    if let restore { source.restore(restore) }
    source.tick(now: 1)
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    source.showGaps([range])
    source.tick(now: 2)
    let id = HomeGap.rowID(lowerBound: range.lowerBound)
    #expect(source.index(of: id) == nil, "the gap inside the span has a row")
    #expect(source.changes.waitingLate.isEmpty)

    hold.decelerating = held
    source.tick(now: 3)
    source.loadGap(HomeTimelineSource.scanRowID, end: end)
    if held {
      for now in 4...6 { source.tick(now: Double(now)) }
      #expect(source.index(of: id) == nil, "the gap row showed during the momentum")
      #expect(source.changes.waitingLate.isEmpty, "the covered gap waits as a late change")
      hold.decelerating = false
    }
    source.tick(now: 7)
    source.tick(now: 8)

    let fill = try #require(batches.first { $0.filledGaps.contains(HomeTimelineSource.scanRowID) })
    guard mutant == nil else {
      #expect(!fill.insertedIDs.contains(id), "the mutant put the gap row in the fill")
      #expect(source.index(of: id) == nil && !source.changes.waitingLate.isEmpty)
      return
    }
    #expect(fill.insertedIDs.contains(id))
    #expect(fill.filledGaps.contains(id))
    #expect(fill.end(of: id) == end)
    #expect(Set(fill.removedIDs).isDisjoint(with: fill.insertedIDs))
    #expect(source.changes.waitingLate.isEmpty)
    let index = try #require(source.index(of: id))
    #expect(source.rowIDs[index - 1] == post(at: range.lowerBound))
    let keys = source.rowIDs.compactMap { source.sortKey($0) }
    #expect(zip(keys, keys.dropFirst()).allSatisfy { $0 < $1 })
    #expect(try world.windowProblems(source).isEmpty)
  }
}
