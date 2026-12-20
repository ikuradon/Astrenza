import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing
import TimelineRows

@testable import TimelineSources

/// A gap row at the top stretch's lower edge and the scan row's loads (decision 0002, "Gaps" with a span): every row
/// stays in timeline order. A newer-end page lands above the gap row, which stays right above the scan row while the
/// page does not pass its oldest end. An older-end page that grows the lower stretch over the gap's oldest end makes
/// the gap reach from the top stretch into the lower one, so its row belongs at its oldest end among the page's posts:
/// it leaves its place in the fill's batch and comes back there under its next id, in the same batch, both named as
/// filled from the older end. The same holds when that page empties the span and the stretches merge. The
/// `scanOlderLeavesGapRow` mutant leaves the row where it shows: the page's posts land on both sides of the scan row,
/// and when the stretches merge, the row keeps its id.
@MainActor
struct HomeScanGapRowTests {
  static let author = TestSigner(label: "scan-gap-author")

  /// `20 + span + 60` notes 100 s apart (at 100, 200, ...), read as a window of the newest 20 and the 60 oldest with
  /// `span` posts between them, a gap from `gapLower` to 300 s above the newest page's oldest post, and the scan
  /// row's reads answered from the notes at once.
  @MainActor
  final class World {
    let posts: [Event]
    let source: HomeTimelineSource
    private(set) var batches: [TimelineApplyBatch] = []

    init(span: Int, gapLower: Int64, mutant: HomeTimelineMutant? = nil) {
      let count = 80 + span
      let posts = (1...count).map {
        HomeScanGapRowTests.author.sign(createdAt: Int64($0) * 100, kind: 1, content: "note \($0)")
      }
      let source = HomeTimelineSource(authors: [HomeScanGapRowTests.author.publicKey], mutant: mutant)
      _ = TimelineOrderWatch(source, recordsIssues: mutant == nil)
      let newest = Array(posts[(count - 20)...].reversed())
      source.start(
        HomeStoreWindow(
          read: HomeWindowRead(
            newest: newest, around: Array(posts[..<60].reversed()), spanTotal: span, tailUnloaded: false)))
      source.showGaps([gapLower...(newest[newest.count - 1].createdAt + 300)])
      let order = { (event: Event) in HomeOrder(createdAt: event.createdAt, id: event.id) }
      source.scanLoadRequested = { [weak source] request in
        let span = posts.reversed().filter { request.above < order($0) && order($0) < request.below }
        let limit = HomeStoreReads.pageLimit
        let page = Array(request.end == .newer ? span.prefix(limit) : span.suffix(limit))
        var read = HomeScanRead(request: request, page: page, reachedEnd: page.count < limit)
        read.remaining = span.count - page.count
        source?.scanLoaded(read)
      }
      source.tick(now: 1)
      self.posts = posts
      self.source = source
      source.addApplyObserver { [weak self] in self?.batches.append($0) }
    }

    /// The rows: a post by its time, a gap row as "gap", the scan row as "scan".
    var labels: [String] {
      source.rowIDs.map { id in
        if id == HomeTimelineSource.scanRowID { return "scan" }
        if HomeGap.lowerBound(of: id) != nil { return "gap" }
        return source.order(id).map { "\($0.createdAt)" } ?? id.rawValue
      }
    }

    /// Posts from `upper` down to `lower` seconds, as labels.
    static func posts(_ upper: Int64, _ lower: Int64) -> [String] {
      stride(from: upper, through: lower, by: -100).map { "\($0)" }
    }

    func gapRow() throws -> TimelineRowID {
      try #require(source.rowIDs.first { HomeGap.lowerBound(of: $0) != nil })
    }

    func load(_ end: HomeLoadEnd) {
      source.loadGap(HomeTimelineSource.scanRowID, end: end)
      source.tick(now: 2)
    }

    /// Every row sorts after the one above it, as the rows that land later are placed.
    func isInOrder() -> Bool {
      let keys = source.rowIDs.compactMap { source.sortKey($0) }
      return zip(keys, keys.dropFirst()).allSatisfy { $0 < $1 }
    }
  }

  @Test func aNewerPageThatDoesNotPassTheGapsOldestEndLandsAboveTheGapRow() throws {
    let world = World(span: 120, gapLower: 8_050)
    let gap = try world.gapRow()
    world.load(.newer)
    #expect(world.labels == World.posts(20_000, 8_100) + ["gap", "scan"] + World.posts(6_000, 100))
    #expect(try world.gapRow() == gap)
    #expect(world.isInOrder())
  }

  @Test(arguments: [nil, HomeTimelineMutant.scanOlderLeavesGapRow])
  func anOlderPageThatReachesTheGapsOldestEndMovesTheGapRowAmongItsPosts(mutant: HomeTimelineMutant?) throws {
    let world = World(span: 120, gapLower: 8_050, mutant: mutant)
    let gap = try world.gapRow()
    world.load(.older)
    guard mutant == nil else {
      #expect(!world.isInOrder(), "the mutant left the rows in order")
      return
    }
    #expect(
      world.labels
        == World.posts(20_000, 18_100) + ["scan"] + World.posts(16_000, 8_100) + ["gap"] + World.posts(8_000, 100))
    #expect(world.isInOrder())
    try expectMoved(gap, in: world)
  }

  @Test(arguments: [nil, HomeTimelineMutant.scanOlderLeavesGapRow])
  func anOlderPageThatEmptiesTheSpanMovesTheGapRowAsTheStretchesMerge(mutant: HomeTimelineMutant?) throws {
    let world = World(span: 30, gapLower: 6_150, mutant: mutant)
    let gap = try world.gapRow()
    world.load(.older)
    guard mutant == nil else {
      // Every post of the page is newer than the gap's oldest end and lands above the row, so a gap row left where it
      // shows still ends in order here: what the mutant breaks is the move under the row's next id.
      #expect(try world.gapRow() == gap, "the mutant moved the gap row")
      return
    }
    #expect(world.labels == World.posts(11_000, 6_200) + ["gap"] + World.posts(6_100, 100))
    #expect(world.isInOrder())
    try expectMoved(gap, in: world)
  }

  @Test func anOlderPageThatStopsAboveTheGapsOldestEndLeavesTheGapRow() throws {
    let world = World(span: 120, gapLower: 17_050)
    let gap = try world.gapRow()
    world.load(.older)
    #expect(
      world.labels
        == World.posts(20_000, 18_100) + ["gap", "scan"] + World.posts(16_000, 100))
    #expect(try world.gapRow() == gap)
    #expect(world.isInOrder())
  }

  /// The fill's batch removed row `gap` and inserted the gap's row under another id, both named as filled from the
  /// older end after the scan row; no id is both removed and inserted.
  private func expectMoved(_ gap: TimelineRowID, in world: World) throws {
    let moved = try world.gapRow()
    #expect(moved != gap)
    #expect(HomeGap.lowerBound(of: moved) == HomeGap.lowerBound(of: gap))
    let batch = try #require(world.batches.first { $0.filledGaps.contains(HomeTimelineSource.scanRowID) })
    #expect(batch.removedIDs.contains(gap))
    #expect(batch.insertedIDs.contains(moved))
    #expect(Set(batch.removedIDs).isDisjoint(with: batch.insertedIDs))
    #expect(batch.filledGaps.first == HomeTimelineSource.scanRowID)
    #expect(batch.filledGaps.contains(gap) && batch.filledGaps.contains(moved))
    #expect(batch.end(of: gap) == .older && batch.end(of: moved) == .older)
  }
}
