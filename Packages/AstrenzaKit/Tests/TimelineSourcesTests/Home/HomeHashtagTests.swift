import HomeTimeline
import NostrKit
import RelayCore
import SyncCore
import Testing

@testable import TimelineSources

private typealias Fix = HomeFixtures

/// A hashtag in Home's place (docs/spec.md, "Timelines"): Home's list over everybody's posts with it. The store holds
/// Home's posts and those of other lists too.
@MainActor @Suite(.hangCap)
struct HomeHashtagTests {
  typealias List = HomeNarrowTests.List
  static let (alice, stranger, newest) = (HomeNarrowTests.alice, HomeNarrowTests.stranger, HomeNarrowTests.newest)

  static func tagged(_ second: Int64, by author: PublicKey = stranger) -> Event {
    Fix.event(author, second, tags: [["t", "nostr"]])
  }

  @Test func itShowsAnybodysPostsWithItAndNothingElse() async throws {
    let post = Self.tagged(Self.newest - 10)
    let list = try await List(
      [
        post, Self.tagged(Self.newest - 20, by: Self.alice), HomeNarrowTests.text(Self.newest),
        HomeNarrowTests.repost(Self.newest - 1, of: post),
      ], condition: nil, hashtag: "nostr")
    #expect(list.posts == [Self.newest - 10, Self.newest - 20])
    let own = Self.tagged(Self.newest + 2, by: Self.alice)
    try await list.deliver([Self.tagged(Self.newest + 1), own, HomeNarrowTests.text(Self.newest + 3)])
    #expect(list.posts.prefix(2) == [Self.newest + 2, Self.newest + 1])
    #expect(list.source.unreadCount == 1, "the account's own post is not unread")
    list.hold.distance = 0
    await list.settle()
    let request = try #require(list.asked.last)
    try await list.answer([Self.tagged(request.through - 1)])
    #expect(list.posts.last == request.through - 1)
  }

  @Test func itOpensWhereItWasLeftAndCountsOnlyItsPosts() async throws {
    let saved = Self.tagged(Self.newest - 50_000)
    let above = (1...900).flatMap { index -> [Event] in
      let second = saved.createdAt + Int64(index) * 10
      return [Self.tagged(second), HomeNarrowTests.text(second + 1)]
    }
    let place = HomeSavedPosition(post: saved.id, offset: 0, marker: saved.homeOrder)
    let list = try await List([saved] + above, condition: nil, hashtag: "nostr", saved: place)
    #expect(list.posts.contains(saved.createdAt))
    #expect(list.source.unreadCount == 900)
    #expect(try #require(list.source.materializer.shape.span?.total) + list.posts.count == 901)
  }

  /// The timeline of a relay is about that relay: what another one sent stays out of it, though the store has it, until
  /// that relay sends it too.
  @Test func aRelaysTimelineShowsWhatThatRelaySentAlone() async throws {
    let relay = RelayURL("wss://relay.example.com")
    let subject = TimelineSubject.filter(try #require(PostFilter(relays: [relay])))
    let elsewhere = HomeNarrowTests.text(Self.newest)
    let list = try await List([HomeNarrowTests.text(Self.newest - 10)], condition: nil, subject: subject, from: relay)
    try await list.deliver([elsewhere], from: RelayURL("wss://other.example.com"))
    #expect(list.posts == [Self.newest - 10])
    try await list.deliver([elsewhere], from: relay)
    #expect(list.posts == [Self.newest, Self.newest - 10])
    let again = try await list.feed.restoringWindow().window
    #expect(again.posts.map(\.createdAt) == [Self.newest, Self.newest - 10])
  }

  /// Nobody here can tell what a search finds: a post with its words shows once a relay found it, stored before or
  /// just come, unless the rest of the filter leaves it out. A condition is judged here on top.
  @Test func aSearchShowsWhatARelayFoundForIt() async throws {
    let relay = RelayURL("wss://relay.example.com")
    let asked = Filter(authors: [Self.alice], kinds: [1], search: "words")
    let subject = TimelineSubject.filter(try #require(PostFilter(relays: [relay], posts: asked)))
    let posts = (0..<4).map { HomeNarrowTests.text(Self.newest - $0) }
    let list = try await List(Array(posts[1...]), condition: nil, subject: subject, from: relay)
    #expect(list.posts.isEmpty)
    list.store.found.withLock { $0 = [posts[0].id, posts[2].id] }
    try await list.deliver([posts[0], posts[1], posts[2], Self.tagged(Self.newest + 5)], from: relay)
    #expect(list.posts == [Self.newest, Self.newest - 2])
    #expect(try await list.feed.restoringWindow().window.posts.map(\.createdAt) == list.posts)
    let media = HomeFeed(
      store: list.store, authors: [], account: Self.alice, condition: HomeCondition(.media), subject: subject)
    #expect(try await media.restoringWindow().window.posts.isEmpty)
  }

  /// Why no relay can be asked is said at the end of what was found.
  @Test func theEndSaysWhyNoRelayIsAsked() async throws {
    let subject = TimelineSubject.filter(
      try #require(
        PostFilter(relays: [RelayURL("wss://relay.example.com")], posts: Filter(kinds: [1], search: "words"))))
    let list = try await List([], condition: nil, subject: subject)
    var conditions = HomeEndConditions()
    (conditions.started, conditions.noRelayReason) = (true, "sorted by something else")
    list.source.setEndConditions(conditions)
    list.tick()
    #expect(list.end == .failed("sorted by something else"))
  }

  /// What a filter names holds for what arrives as for what is stored: neither another post of the person nor their
  /// repost gets in while the timeline is open.
  @Test(arguments: [[1], [1, 6]]) func whatArrivesFitsTheWholeFilter(kinds: [Int]) async throws {
    let tags = kinds == [1] ? [:] : ["t": ["nostr"]]
    let filter = try #require(PostFilter(posts: Filter(authors: [Self.alice], kinds: kinds, tagValues: tags)))
    let post = Self.tagged(Self.newest - 10, by: Self.alice)
    let list = try await List([post], condition: nil, subject: .filter(filter))
    let repost = HomeNarrowTests.repost(Self.newest + 1, of: post)
    try await list.deliver([
      repost, Self.tagged(Self.newest + 2, by: Self.alice), Self.tagged(Self.newest + 3),
      HomeNarrowTests.text(Self.newest),
    ])
    let untagged = tags.isEmpty ? [Self.newest] : []
    #expect(list.posts == [Self.newest + 2] + untagged + [Self.newest - 10])
    #expect(try await list.feed.restoringWindow().window.posts.map(\.createdAt) == list.posts)
  }

  /// With a condition, a repost the relay sent waits for its post there too.
  @Test func aRepostOnARelayShowsOnceItsPostIsStored() async throws {
    let relay = RelayURL("wss://relay.example.com")
    let subject = TimelineSubject.filter(try #require(PostFilter(relays: [relay])))
    let picture = HomeNarrowTests.picture(50, by: Self.stranger)
    let elsewhere = HomeNarrowTests.repost(Self.newest - 2, of: picture)
    let list = try await List([HomeNarrowTests.repost(Self.newest - 1, of: picture)], subject: subject, from: relay)
    list.store.add([elsewhere])
    #expect(list.posts.isEmpty)
    try await list.deliver([picture])
    #expect(list.posts == [Self.newest - 1])
  }

  /// A relay that sent nothing yet: that is known without going through all the store holds from before the timeline.
  @Test func openingARelaysTimelineDoesNotReadWhatIsOlder() async throws {
    let subject = TimelineSubject.filter(try #require(PostFilter(relays: [RelayURL("wss://relay.example.com")])))
    let older = (0..<300).map { HomeNarrowTests.text(Self.newest - 100_000 - $0) }
    let list = try await List(older, condition: nil, subject: subject, from: RelayURL("wss://other.example.com"))
    #expect(list.posts.isEmpty && list.store.handedOut.withLock(\.self) == 0)
  }

  /// Muted posts leave Home. Whoever opens the timeline of a muted hashtag came to look at it, as with its own list.
  @Test func aMutedHashtagsPostsAreOneLineEach() async throws {
    let rules = MuteRules([MuteItem(kind: .hashtag, value: "nostr")], account: nil, at: 0, version: 1)
    let list = try await List([Self.tagged(Self.newest)], condition: nil, hashtag: "nostr", mutes: rules)
    try await list.deliver([Self.tagged(Self.newest + 1)])
    #expect(list.posts == [Self.newest + 1, Self.newest])
    #expect(list.source.rowIDs.compactMap { list.source.post($0)?.mute } == [HomeMute.collapsed, .collapsed])
  }

  /// So with the Home of somebody muted: the others' posts are there, theirs are one line.
  @Test func aMutedPersonsOwnPostsAreOneLineInTheirHome() async throws {
    let rules = MuteRules([MuteItem(kind: .person, value: Self.stranger.hex)], account: nil, at: 0, version: 1)
    let people = [Self.alice, Self.stranger]
    let store = HomeNarrowTests.Events()
    store.add([Fix.event(Self.alice, 20), Fix.event(Self.stranger, 10)])
    let feed = HomeFeed(store: store, authors: people, mutes: rules)
    let source = HomeTimelineSource(authors: Set(people), mutes: rules, host: .manual())
    source.isAbout(.home(of: Self.stranger))
    source.start(try await feed.restoringWindow().window)
    source.tick(now: 1)
    #expect(source.rowIDs.compactMap { source.post($0)?.mute } == [HomeMute.none, .collapsed])
  }
}
