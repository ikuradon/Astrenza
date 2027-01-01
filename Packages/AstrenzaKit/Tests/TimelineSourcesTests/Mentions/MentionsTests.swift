import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// What Mentions lists and what its badge counts (docs/spec.md, "Mentions"), from the store to the rows.
@MainActor @Suite(.hangCap)
struct MentionsTests {
  nonisolated static let me = TestSigner(label: "mentions-me")
  nonisolated static let alice = TestSigner(label: "mentions-alice")
  nonisolated static let bob = TestSigner(label: "mentions-bob")

  nonisolated static func note(
    _ second: Int64, by author: TestSigner, to people: [TestSigner] = [], tags: [NostrKit.Tag] = []
  ) -> Event {
    let named: [NostrKit.Tag] = people.map { ["p", $0.publicKey.hex] }
    return author.sign(createdAt: second, kind: 1, tags: tags + named, content: "note \(second)")
  }

  nonisolated static func reaction(
    _ second: Int64, by author: TestSigner, to post: Event, _ content: String = "+", tags: [NostrKit.Tag] = [],
    people: [TestSigner] = [me]
  ) -> Event {
    let named: [NostrKit.Tag] = [["e", post.id.hex]] + people.map { ["p", $0.publicKey.hex] }
    return author.sign(createdAt: second, kind: 7, tags: tags + named, content: content)
  }

  nonisolated static func repost(_ second: Int64, by author: TestSigner, of post: Event) -> Event {
    let named: [NostrKit.Tag] = [["e", post.id.hex], ["p", post.pubkey.hex], ["p", me.publicKey.hex]]
    return author.sign(createdAt: second, kind: 6, tags: named, content: "")
  }

  typealias Store = PostThreadSourceTests.SharedStore

  nonisolated static func rules(_ items: MuteItem...) -> MuteRules {
    MuteRules(items, account: me.publicKey, at: 0, version: 1)
  }

  nonisolated static func feed(_ events: [Event], mutes: MuteRules = .none) -> MentionsFeed {
    MentionsFeed(store: Store(events), account: me.publicKey, mutes: mutes)
  }

  static func source(_ page: HomeStorePage) -> HomeTimelineSource {
    let source = HomeTimelineSource(mentionsOf: me.publicKey, host: .manual())
    source.start(page.events, context: page.context, cut: false, muted: page.muted)
    source.tick(now: 1)
    return source
  }

  static func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  /// Replies, mentions, quotes, reposts and reactions, newest first; also after the relays send them again. Two who
  /// reacted to one post after another share a row. The account's post is in the card of what somebody did with it.
  @Test func everyKindShowsOnce() async throws {
    let mine = Self.note(100, by: Self.me)
    let entries = [
      Self.note(700, by: Self.bob, to: [Self.me], tags: [["q", mine.id.hex]]),
      Self.repost(600, by: Self.bob, of: mine),
      Self.reaction(500, by: Self.bob, to: mine, "🔥"),
      Self.note(300, by: Self.alice, to: [Self.me], tags: [["e", mine.id.hex, "", "root"]]),
      Self.note(200, by: Self.alice, to: [Self.bob, Self.me]),
    ]
    let another = Self.reaction(400, by: Self.alice, to: mine)
    let feed = Self.feed(entries + [another, mine])
    let source = Self.source(try await feed.page(below: nil))
    let again = try await feed.judged(entries + [another, mine])
    source.receive(again.events, context: again.context, muted: again.muted)
    source.tick(now: 2)
    #expect(source.rowIDs == Self.ids(entries) + [HomeTimelineSource.gapRowID])
    let posts = entries.compactMap { source.post(HomeTimelineSource.rowID($0.id)) }
    #expect(posts.map(\.activity) == [nil, .repost, .reaction(content: "🔥", emojiURL: nil), nil, nil])
    #expect(posts.map(\.people.count) == [1, 1, 2, 1, 1])
    #expect(posts[2].signs.map(\.activity).last == .reaction(content: "+", emojiURL: nil))
    #expect(posts[1...2].allSatisfy { $0.card?.post?.text == "note 100" })
  }

  /// The account's own, a "-", what is about somebody else's post though it names the account, what names nobody here,
  /// and what the mutes cover: a person, and everything in a conversation.
  @Test func whatIsNoNewsIsLeftOut() async throws {
    let mine = Self.note(100, by: Self.me)
    let start = Self.note(90, by: Self.bob)
    let answer = Self.note(110, by: Self.me, to: [Self.bob], tags: [["e", start.id.hex, "", "root"]])
    let theirs = Self.note(120, by: Self.bob, to: [Self.me])
    let muted = TestSigner(label: "mentions-muted")
    let left = [
      Self.note(200, by: Self.me, to: [Self.me]),
      Self.reaction(210, by: Self.alice, to: mine, "-"),
      Self.reaction(220, by: Self.alice, to: theirs, people: [Self.bob, Self.me]),
      Self.repost(230, by: Self.alice, of: theirs),
      Self.note(240, by: Self.alice, to: [Self.bob]),
      Self.note(250, by: muted, to: [Self.me]),
      Self.reaction(260, by: muted, to: mine),
      Self.repost(270, by: muted, of: mine),
      Self.note(280, by: Self.alice, to: [Self.me], tags: [["e", start.id.hex, "", "root"]]),
      Self.reaction(290, by: Self.alice, to: answer),
      Self.repost(300, by: Self.alice, of: answer),
    ]
    let rules = Self.rules(
      MuteItem(kind: .person, value: muted.publicKey.hex), MuteItem(kind: .conversation, value: start.id.hex))
    let stored = [mine, start, answer, theirs] + left
    let feed = Self.feed(stored, mutes: rules)
    let source = Self.source(try await feed.page(below: nil))
    let batch = try await feed.judged(stored)
    source.receive(batch.events, context: batch.context, muted: batch.muted)
    source.tick(now: 2)
    #expect(source.rowIDs == Self.ids([theirs]) + [HomeTimelineSource.gapRowID])
    let seen = MentionsSeen(TimelineCursor(createdAt: 0, id: mine.id))
    #expect(try await feed.newCount(after: seen, now: 1_000, cap: 100) == 1)
  }

  /// A reaction whose post is not stored counts by its last `p` tag. Once the post comes and is somebody else's, the
  /// row leaves: it would show anybody's post as the account's.
  @Test func aRowAboutAPostThatTurnsOutToBeAnothersLeaves() async throws {
    let theirs = Self.note(100, by: Self.bob)
    let reaction = Self.reaction(200, by: Self.alice, to: theirs)
    let store = Store([reaction])
    let feed = MentionsFeed(store: store, account: Self.me.publicKey)
    let source = Self.source(try await feed.page(below: nil))
    try #require(source.rowIDs.first == Self.ids([reaction])[0])
    store.add([theirs])
    let batch = try await feed.judged([theirs])
    source.receive(batch.events, context: batch.context, muted: batch.muted)
    source.tick(now: 2)
    #expect(source.rowIDs == [HomeTimelineSource.gapRowID])
  }

  /// A quoted note that arrives after the row shows with its author's name, though the profile was stored before and never
  /// comes again.
  @Test func aQuotedNoteThatComesLaterHasItsAuthorsName() async throws {
    let profile = Self.bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob"}"#)
    let quoted = Self.note(100, by: Self.bob)
    let quote = Self.note(200, by: Self.alice, to: [Self.me], tags: [["q", quoted.id.hex]])
    let store = Store([profile, quote])
    let feed = MentionsFeed(store: store, account: Self.me.publicKey)
    let source = Self.source(try await feed.page(below: nil))
    store.add([quoted])
    let batch = try await feed.judged([quoted])
    source.receive(batch.events, context: batch.context, muted: batch.muted)
    source.tick(now: 2)
    #expect(source.post(HomeTimelineSource.rowID(quote.id))?.card?.post?.profile?.name == "Bob")
  }

  /// Anybody can write to the account: no relay they name is one to look a note up on.
  @Test func nobodyWhoWritesPicksARelay() throws {
    let quote = Self.note(
      200, by: Self.alice, tags: [["q", Self.note(100, by: Self.bob).id.hex, "wss://theirs.example.com"]])
    #expect(HomePost(event: quote)?.card?.hints.explicit == ["wss://theirs.example.com"])
    #expect(try #require(HomePost(event: quote, showsActivity: true)?.card).hints.explicit == [])
  }

  /// A page of events that name the account and do not count is not the end of the list.
  @Test func aPageReadsPastWhatDoesNotCount() async throws {
    let mine = Self.note(100, by: Self.me)
    let old = Self.reaction(200, by: Self.alice, to: mine)
    let dislikes = (0..<150).map { Self.reaction(1_000 + $0, by: Self.bob, to: mine, "-") }
    let page = try await Self.feed([mine, old] + dislikes).page(below: nil)
    #expect(page.events == [old])
    #expect(!page.cut)
  }

  @Test func theBadgeCountsWhatCameSince() async throws {
    let mine = Self.note(100, by: Self.me)
    let entries = (0..<120).map { Self.reaction(1_000 + $0, by: Self.alice, to: mine) }
    let deletion = Self.alice.sign(createdAt: 2_000, kind: 5, tags: [["e", entries[119].id.hex]], content: "")
    let later = Self.note(9_000, by: Self.bob, to: [Self.me])
    let feed = Self.feed([mine, deletion, later] + entries)
    func count(after entry: Event, now: Int64 = 5_000) async throws -> Int {
      try await feed.newCount(after: MentionsSeen(TimelineCursor(entry)), now: now, cap: 100)
    }
    #expect(try await count(after: entries[116]) == 2, "one of three was taken back")
    #expect(try await count(after: entries[116], now: 9_000) == 3, "a post dated later counts at its time")
    #expect(try await count(after: entries[0]) == 100)
    #expect(try await count(after: later, now: 9_000) == 0)
  }

  /// A new entry goes in above without waiting (there is no header above it), and whoever counts what is new hears of it
  /// once it is on screen.
  @Test func aNewEntryGoesInAboveTheNewestOne() async throws {
    let feed = Self.feed([])
    let first = Self.note(100, by: Self.alice, to: [Self.me])
    let source = Self.source(try await feed.judged([first]))
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    let placement = Placement()
    source.rowPlacement = placement
    var heard: [EventID?] = []
    source.profile?.actions = { if case .showsNewest(let order) = $0 { heard.append(order?.id) } }
    source.tick(now: 2)
    let new = Self.note(200, by: Self.bob, to: [Self.me])
    placement.hidden = Self.ids([new])
    let batch = try await feed.judged([new])
    source.receive(batch.events, context: batch.context, muted: batch.muted)
    source.tick(now: 3)
    #expect(source.rowIDs == Self.ids([new, first]) + [HomeTimelineSource.gapRowID])
    #expect(source.waitingLateCount == 0)
    placement.hidden = []
    source.tick(now: 4)
    #expect(heard == [first.id, nil, new.id])
  }

  private final class Placement: TimelineRowPlacement {
    var hidden: [TimelineRowID] = []
    func rulerOffset(of id: TimelineRowID) -> CGFloat? { 0 }
    func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool { !hidden.contains(id) }
  }
}
