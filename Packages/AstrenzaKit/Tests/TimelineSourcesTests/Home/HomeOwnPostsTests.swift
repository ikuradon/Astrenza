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

  private func open(
    _ events: [Event], saved: HomeSavedPosition? = nil, gaps: [ClosedRange<Int64>] = [],
    reached: [ClosedRange<Int64>]? = nil, floor: Int64
  ) async throws -> List {
    try await List(
      events, condition: nil, hashtag: "nostr", saved: saved, gaps: gaps, reached: reached, homeFloor: floor)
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
  /// marked right above the post being read, not at the far end of the gap.
  @Test func openedAgainItMarksWhatIsMissingAtItsPlace() async throws {
    let (place, floor) = (Self.post(40_000), Self.newest - 50_000)
    let saved = HomeSavedPosition(post: place.id, offset: -7, marker: place.homeOrder, floor: floor)
    let events = [Self.post(0), Self.post(30_000), place, Self.post(45_000), Self.post(60_000)]
    let list = try await open(events, saved: saved, gaps: [floor...(Self.start - 1)], floor: floor)
    #expect(list.posts == [0, 30_000, 40_000, 45_000].map { Self.newest - $0 })
    #expect(list.source.pendingRestore?.rowID == HomeTimelineSource.rowID(place.id))
    #expect(list.gaps == [(place.createdAt + 1)...(Self.start - 1)])
    #expect(list.source.rowIDs.firstIndex(of: HomeGap.rowID(lowerBound: place.createdAt + 1)) == 2)
    list.source.readingAnchor = TimelineAnchor(rowID: HomeTimelineSource.rowID(place.id), offset: -7)
    #expect(list.source.savedPosition?.floor == floor)
    list.source.showGaps([])
    list.hold.distance = 0
    await list.settle()
    #expect(list.gaps.isEmpty)
  }

  /// A relay that cannot be reached is missing around the place at every opening, and no tap would help: nothing says so
  /// beside the post being read. One reached only when the reader went on upwards is marked right above the screen.
  @Test func onlyWhatARelayThatIsReachedHasIsMarkedAtItsPlace() async throws {
    let (place, floor) = (Self.post(40_000), Self.newest - 50_000)
    let saved = HomeSavedPosition(post: place.id, offset: 0, marker: place.homeOrder, floor: floor)
    let (next, above) = (Self.post(35_000), Self.post(30_000))
    let gap = floor...Self.newest
    let list = try await open(
      [Self.post(0), above, next, place, Self.post(45_000)], saved: saved, gaps: [gap], reached: [], floor: floor)
    #expect(list.source.pendingRestore != nil && list.gaps.isEmpty)
    list.source.didRestore()
    list.hold.rowsOnScreen = [HomeTimelineSource.rowID(next.id), HomeTimelineSource.rowID(place.id)]
    list.source.showGaps([gap], reached: [])
    await list.settle()
    #expect(list.gaps.isEmpty)
    list.source.showGaps([gap], reached: [gap])
    await list.settle()
    #expect(list.gaps == [(next.createdAt + 1)...Self.newest])
    #expect(list.source.rowIDs.firstIndex(of: HomeGap.rowID(lowerBound: next.createdAt + 1)) == 2)
  }

  /// Whoever writes a post chooses its date. One dated at the last second there is stands at the top, and with it as the
  /// place the list was left at every opening ended the app.
  @Test func aPostDatedAtTheLastSecondIsAPlaceLikeAnyOther() async throws {
    let floor = Self.newest - 50_000
    let (top, below) = (HomeHashtagTests.tagged(.max), Self.post(0))
    let gap = Self.start...(Self.newest - 10)
    let saved = HomeSavedPosition(post: top.id, offset: 0, marker: top.homeOrder, floor: floor)
    let list = try await open([top, below, Self.post(30_000)], saved: saved, gaps: [gap], reached: [gap], floor: floor)
    #expect(list.posts.first == .max && list.source.pendingRestore?.rowID == HomeTimelineSource.rowID(top.id))
    // The same post at the top of the screen, when its relay is reached only then.
    let scrolled = try await open(
      [top, below, Self.post(30_000)],
      saved: HomeSavedPosition(post: below.id, offset: 0, marker: below.homeOrder, floor: floor), gaps: [gap],
      reached: [], floor: floor)
    scrolled.source.didRestore()
    scrolled.hold.rowsOnScreen = [HomeTimelineSource.rowID(top.id)]
    scrolled.source.showGaps([gap], reached: [gap])
    await scrolled.settle()
    #expect(scrolled.gaps == [gap])
  }

  /// Somebody whose relay is away is missing all of the time, the others only since the list was left: their marker is
  /// where Home would have it.
  @Test func whatRelaysThatAreAwayLackHidesNoMarkerOfTheOthers() async throws {
    let (place, floor) = (Self.post(40_000), Self.newest - 50_000)
    let saved = HomeSavedPosition(post: place.id, offset: 0, marker: place.homeOrder, floor: floor)
    let left = Self.newest - 20_000
    let list = try await open(
      [Self.post(0), Self.post(30_000), place], saved: saved, gaps: [floor...Self.newest],
      reached: [left...Self.newest], floor: floor)
    #expect(list.gaps == [left...Self.newest])
  }

  /// A hashtag is read from relays. The row that leaves because one of them is away counts no people.
  @Test func aRowThatLeavesInAHashtagCountsRelays() async throws {
    let gap = (Self.newest - 100)...(Self.newest - 50)
    let list = try await open([Self.post(0), Self.post(200)], gaps: [gap], floor: Self.start)
    #expect(list.gaps == [gap])
    list.hold.onScreen = true
    list.source.showGaps([], unreachable: [[gap]])
    await list.settle()
    guard case .homeGap(let row) = list.source.row(HomeGap.rowID(lowerBound: gap.lowerBound))?.content else {
      Issue.record("the row left while it was on screen")
      return
    }
    #expect(row.load.unreachableLabel == "Posts from 1 relay can't be loaded right now")
    #expect(
      HomeGap.Load.relaysUnreachable(2).unreachableLabel == "Posts from 2 relays can't be loaded right now")
    #expect(HomeGap.Load.unreachable(1).unreachableLabel == "Posts from 1 person can't be loaded right now")
  }

  @Test func theLastRowSaysThatTheFollowListIsMissing() async throws {
    let list = try await open([Self.post(0)], floor: Self.start)
    var conditions = HomeEndConditions()
    (conditions.started, conditions.homeFloor, conditions.people) = (true, Self.start, .missesFollowList)
    list.source.setEndConditions(conditions)
    list.tick()
    #expect(list.end?.reason == TimelineEnd.people(.missesFollowList, loading: false).reason && list.end?.reason != nil)
  }
}
