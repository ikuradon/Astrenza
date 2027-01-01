import HomeTimeline
import NostrKit
import RelayCore
import ResolverCore
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

private typealias Fix = HomeFixtures

/// A store that always has older posts, and never a picture.
private struct EndlessWords: EventStore {
  func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { InsertResult() }
  func event(id: EventID) throws -> Event? { nil }
  func relays(seen id: EventID) throws -> Set<RelayURL> { [] }
  func events(matching filter: Filter) throws -> [Event] { [] }
  func timelinePage(
    matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event] {
    let newest = cursor?.createdAt ?? 1_000_000
    return (1...Int64(limit)).map { Fix.event(Fix.key(1), newest - $0, content: "words") }
  }
}

/// What a timeline with a condition looks up, asks for and takes late.
extension HomeNarrowTests {
  // MARK: Reposts

  /// A repost's post is no row of its own, but the repost draws it: with its author, and with what it quotes.
  @Test func aLookedUpPostComesWithItsAuthorAndItsQuote() async throws {
    let quoted = Fix.event(Self.stranger, 40, content: "quoted")
    let target = Fix.event(Self.stranger, 50, tags: [["q", quoted.id.hex]], content: "words")
    let repost = Self.repost(Self.newest, of: target)
    let list = try await List(
      [repost, quoted, Fix.profile(Self.stranger, 30, name: "Stranger")], condition: HomeCondition(.reposts))
    try await list.deliver([target])
    let shown = try #require(list.source.post(HomeTimelineSource.rowID(repost.id))?.repostedPost)
    #expect(shown.profile?.name == "Stranger")
    #expect(shown.card?.note != nil)
  }

  /// More reposts than one lookup takes: those whose posts nobody has make room for the ones below them.
  @Test func postsNobodyHasDoNotKeepTheNextFromBeingLookedUp() async throws {
    let reposts = (1...150).map { Self.repost(Self.newest - $0, of: Self.picture($0, by: Self.stranger)) }
    let list = try await List([Self.picture(Self.newest), Self.picture(Self.newest - 1_000)] + reposts)
    let lookups = Lookups()
    list.source.resolverFeed = lookups
    list.hold.window = TimelineResolveWindow(visible: list.source.rowIDs, ahead: [])
    list.tick()
    let first = Set(lookups.wanted)
    #expect(first.count == 100)
    list.source.receive(resolved: [.notes(notFound: first, failed: [])])
    list.tick()
    #expect(first.union(lookups.wanted).count == 150)
  }

  /// Between the newest page and the place it was left at the posts are only counted, but a repost there is looked up.
  @Test func aRepostAmongThePostsOnlyCountedIsLookedUp() async throws {
    let saved = Self.picture(Self.newest - 50_000)
    let above = (1...1_400).map { Self.picture(saved.createdAt + Int64($0) * 10) }
    let target = Self.picture(50, by: Self.stranger)
    let repost = Self.repost(saved.createdAt + 9_005, of: target)
    let list = try await List([saved, repost] + above, saved: HomeSavedPosition(post: saved.id, offset: 0))
    let span = try #require(list.source.materializer.shape.span)
    let lookups = Lookups()
    list.source.resolverFeed = lookups
    list.hold.window = TimelineResolveWindow(visible: list.source.rowIDs, ahead: [])
    list.tick()
    #expect(lookups.wanted == [target.postName])
    try await list.deliver([target])
    #expect(list.source.materializer.shape.span?.total == span.total + 1)
  }

  // MARK: The end

  /// Every slice after the tap has one picture, alone or among many posts. Where Home is dense the slices stay an hour
  /// long.
  @Test(arguments: [false, true]) func oneTapAsksForFiveSlicesAtMost(isDense: Bool) async throws {
    let list = try await List([Self.picture(Self.newest)])
    func answer(with pictures: [Int64]) async throws {
      let through = try #require(list.asked.last).through
      let words = isDense ? (0..<60).map { Self.text(through - $0) } : []
      try await list.answer(words + pictures.map { Self.picture(through - $0) })
    }
    list.hold.distance = 0
    await list.settle()
    for _ in 1...5 { try await answer(with: []) }
    #expect(list.asked.count == 5 && list.end?.isTappable == true)
    // What the tap brings puts the end out of reach, so only the tap asks on.
    list.hold.distance = 10
    list.source.loadGap(HomeTimelineSource.gapRowID, end: .newer)
    await list.settle()
    for round in 1...5 {
      #expect(list.asked.count == 5 + round)
      try await answer(with: [1])
    }
    #expect(list.asked.count == 10)
    // The last slice's picture is stored: it shows once the reader comes near the end.
    #expect(list.posts.count == 5)
    if isDense { #expect(Set(list.asked.map(\.span)) == [3_600]) }
  }

  // MARK: Leaving

  /// Another timeline is chosen while this one looks through a long stretch without a picture.
  @Test func aLongReadHoldsUpNoSaveAndEndsOnceTheListIsLeft() async throws {
    let places = MemoryHomePosition()
    let feed = HomeFeed(
      store: EndlessWords(), authors: [Self.alice], condition: HomeCondition(.media), positions: places)
    let read = Task { try await feed.older(HomeOlderRequest(below: nil, floor: nil, number: 1)) }
    let opening = Task { try await feed.restoringWindow() }
    let place = HomeSavedPosition(post: Self.text(Self.newest).id, offset: -12)
    await feed.save(place)
    #expect(try places.homePosition() == place)
    // A run that is cancelled ends its read of the window.
    opening.cancel()
    await #expect(throws: CancellationError.self) { _ = try await opening.value }
    await feed.leave()
    await #expect(throws: CancellationError.self) { _ = try await read.value }
  }

  // MARK: Late posts

  /// Posts are missing above the newest picture. An older one that comes now lands between the two rows on screen: it
  /// waits, as it does in Home, whose newest post stands above the gap.
  @Test func aPostBelowTheTopGapRowIsLate() async throws {
    let gap = (Self.newest - 500)...(Self.newest - 400)
    let list = try await List([Self.text(Self.newest), Self.picture(Self.newest - 1_000)], gaps: [gap])
    #expect(list.gaps == [gap])
    list.hold.onScreen = true
    let (late, new) = (Self.picture(Self.newest - 600), Self.picture(Self.newest + 1))
    try await list.deliver([late])
    #expect(list.posts == [Self.newest - 1_000])
    #expect(list.source.unreadCount == 0)
    try await list.deliver([new])
    #expect(list.posts == [new.createdAt, Self.newest - 1_000])
    #expect(list.source.unreadCount == 1)
    list.hold.onScreen = false
    list.tick()
    #expect(list.posts == [new.createdAt, late.createdAt, Self.newest - 1_000])
  }
}
