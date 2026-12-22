import HomeTimeline
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Posts missing at the end of Home (decision 0002, "End slices"): one row closes the list, and the older posts' load
/// brings them.
extension HomeEndTests {
  /// A first launch: the relays' newest pages end above where Home starts, and the store holds nothing below. One row
  /// closes the list, and its load brings the missing posts with the next older ones.
  @Test func postsMissingAtTheEndHaveNoRowOfTheirOwnAndLoadWithTheOlderOnes() throws {
    let list = try List([Self.newest, Self.newest - 5_000])
    let missing = Self.homeFloor...(Self.newest - 2_000)
    list.source.showGaps([missing])
    list.ticks(3)
    #expect(list.loadRows == [HomeTimelineSource.gapRowID])
    list.hold.distance = 0
    list.ticks(3)
    let request = try #require(list.asked.first)
    #expect(request.through == missing.upperBound)
    #expect(request.through - request.span < Self.homeFloor)
    list.source.showGaps([])
    try list.answer(posts: [Self.newest - 3_000, Self.homeFloor - 10])
    list.ticks(6)
    #expect(list.posts == [0, 3_000, 5_000, 50_010].map { Self.newest - $0 })
    #expect(list.loadRows == [HomeTimelineSource.gapRowID])
  }

  /// What the end could not load is marked like any gap, once posts stand below it; until then the end row says so.
  @Test func aGapTheEndCouldNotLoadGetsItsRowWhenOlderPostsFollow() throws {
    let list = try List([Self.newest])
    let upper = Self.newest - 2_000
    list.source.showGaps([Self.homeFloor...upper])
    list.hold.distance = 0
    list.ticks(3)
    let first = try #require(list.asked.first)
    let lower = first.through - first.span
    list.source.showGaps([lower...upper])
    try list.answer(.answered(holes: true, cut: false), posts: [lower + 10])
    list.ticks(6)
    #expect(list.loadRows == [HomeTimelineSource.gapRowID])
    #expect(list.end == .loadingPartly)
    try list.answer(posts: [lower - 10])
    list.ticks(6)
    #expect(list.source.rowIDs.dropFirst(2).first == HomeGap.rowID(lowerBound: lower))
    #expect(list.posts == [Self.newest, lower + 10, lower - 10])
    #expect(list.end == .loading)
  }

  /// Offline and on mobile data the end only goes on to what the relays answered before; a tap brings the missing posts.
  @Test func onMobileDataTheMissingPostsWaitForTheTap() throws {
    let list = try List([Self.newest])
    let upper = Self.newest - 2_000
    list.source.showGaps([Self.homeFloor...upper])
    list.set { $0.costly = true }
    list.hold.distance = 0
    list.ticks(3)
    try list.answer(.waiting(.mobileData))
    list.ticks(3)
    #expect(list.loadRows == [HomeTimelineSource.gapRowID])
    #expect(list.end == .more)
    list.source.loadGap(HomeTimelineSource.gapRowID)
    list.ticks(2)
    #expect(list.asked.map(\.through) == [Self.homeFloor, upper])
    // The missing posts are no older ones: the tap goes on. A relay missed its part, and the next tap asks it again.
    let lower = list.asked[1].through - list.asked[1].span
    list.source.showGaps([lower...upper])
    try list.answer(.answered(holes: true, cut: false), posts: (0..<30).map { upper - 10 - $0 })
    list.ticks(3)
    #expect(list.asked.map(\.tapped) == [false, true, true])
    try list.answer(.waiting(.mobileData))
    list.ticks(3)
    #expect(list.end == .failed("Some relays did not answer"))
    list.source.loadGap(HomeTimelineSource.gapRowID)
    list.ticks(2)
    #expect(list.asked.last?.through == upper)
  }

  /// One relay never answers: the marker of what it misses stays as long as posts stand below it, whatever the end asks.
  @Test func aGapAbovePostsKeepsItsRowWhileTheEndLoads() throws {
    let list = try List([Self.newest, Self.newest - 70_000])
    list.source.showGaps([Self.homeFloor...Self.newest])
    list.ticks(3)
    #expect(list.gapPlaces == [1])
    list.hold.distance = 0
    list.ticks(3)
    let request = try #require(list.asked.first)
    #expect(list.gapPlaces == [1])
    list.source.showGaps([(request.through - request.span)...Self.newest])
    try list.answer(.answered(holes: true, cut: false))
    list.ticks(6)
    #expect(list.gapPlaces == [1])
  }

  /// The list opens on part of what the device holds: a gap that reaches below that part shows at once, not only when
  /// the posts under it are read.
  @Test func aGapAboveUnreadStoredPostsHasItsRow() throws {
    let count = Int64(HomeStoreReads.pageLimit + 50)
    let list = try List((0..<count).map { Self.newest - $0 })
    list.source.showGaps([(Self.newest - count + 10)...Self.newest])
    list.ticks(3)
    #expect(list.gapPlaces == [list.posts.count])
  }
}
