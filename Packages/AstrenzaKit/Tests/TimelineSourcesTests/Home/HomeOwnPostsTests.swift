import HomeTimeline
import NostrKit
import SyncCore
import Testing

@testable import TimelineSources

/// Where a timeline with posts of its own begins (docs/spec.md, "Timelines"): its sync covers all of its people from
/// one second on. Below, the store may hold posts of some of them, for Home or a profile, and nothing says whose are
/// missing.
@MainActor @Suite(.hangCap)
struct HomeOwnPostsTests {
  typealias List = HomeNarrowTests.List
  static let newest = HomeNarrowTests.newest
  /// Six hours before the newest post.
  static let start = newest - 21_600

  private static func post(_ ago: Int64) -> Event { HomeHashtagTests.tagged(newest - ago) }

  private func open(_ events: [Event], saved: HomeSavedPosition? = nil, gaps: [ClosedRange<Int64>] = [], floor: Int64)
    async throws -> List
  {
    try await List(events, condition: nil, hashtag: "nostr", saved: saved, gaps: gaps, homeFloor: floor)
  }

  @Test func theFirstOpeningEndsWhereItsSyncBegan() async throws {
    let list = try await open([Self.post(0), Self.post(30_000)], floor: Self.start)
    #expect(list.posts == [Self.newest])
    list.hold.distance = 0
    await list.settle()
    #expect(list.posts == [Self.newest], "the relays were not asked for the others' posts yet")
    let slice = try #require(list.asked.last)
    #expect(slice.through == Self.start)
    try await list.answer([Self.post(22_000)])
    while list.posts.count < 3 { try await list.answer() }
    #expect(list.posts == [0, 22_000, 30_000].map { Self.newest - $0 })
  }

  /// Everything stored is older than that: the seconds between are asked for before it shows.
  @Test func nothingShowsAcrossTimeNobodyAskedAbout() async throws {
    let list = try await open([Self.post(50_000), Self.post(50_100)], floor: Self.start)
    #expect(list.posts.isEmpty)
    let (new, late) = (Self.post(-5), Self.post(40_000))
    try await list.deliver([new, late])
    #expect(list.posts == [Self.newest + 5])
    list.hold.distance = 0
    await list.settle()
    #expect(list.asked.first?.through == Self.start)
    while list.posts.count < 4 { try await list.answer() }
    #expect(list.posts == [-5, 40_000, 50_000, 50_100].map { Self.newest - $0 })
  }

  /// It was here before, and its people or relays are others now: it opens at its place, with what is missing around it
  /// marked right below the post being read, not at the far end of the gap.
  @Test func openedAgainItMarksWhatIsMissingAtItsPlace() async throws {
    let (place, floor) = (Self.post(40_000), Self.newest - 50_000)
    let saved = HomeSavedPosition(post: place.id, offset: -7, marker: place.homeOrder, floor: floor)
    let events = [Self.post(0), Self.post(30_000), place, Self.post(45_000), Self.post(60_000)]
    let list = try await open(events, saved: saved, gaps: [floor...(Self.start - 1)], floor: floor)
    #expect(list.posts == [0, 30_000, 40_000, 45_000].map { Self.newest - $0 })
    #expect(list.source.pendingRestore?.rowID == HomeTimelineSource.rowID(place.id))
    #expect(list.gaps == [place.createdAt...(Self.start - 1)])
    let rows = list.source.rowIDs
    #expect(rows.firstIndex(of: HomeGap.rowID(lowerBound: place.createdAt)) == 3)
    list.source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(place.id), offset: -7)
    #expect(list.source.savedPosition?.floor == floor)
    list.source.showGaps([])
    list.hold.distance = 0
    await list.settle()
    #expect(list.gaps.isEmpty)
  }

  @Test func theLastRowSaysThatTheFollowListIsMissing() async throws {
    let list = try await open([Self.post(0)], floor: Self.start)
    var conditions = HomeEndConditions()
    (conditions.started, conditions.homeFloor, conditions.missesFollowList) = (true, Self.start, true)
    list.source.setEndConditions(conditions)
    list.tick()
    #expect(list.end?.reason == TimelineEnd.peopleUnknown(loading: false).reason && list.end?.reason != nil)
  }
}
