import AlertCore
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import TimelineSources

/// What a notification tells of (docs/spec.md, "Notifications").
@Suite(.hangCap)
struct MentionNewsTests {
  private typealias World = MentionsTests
  private static let me = MentionsTests.me
  private static let alice = MentionsTests.alice
  private static let bob = MentionsTests.bob
  private static let mine = MentionsTests.note(100, by: me)
  private static let offer = String(repeating: "lamps ", count: 20)

  private static func reply(_ second: Int64, by author: TestSigner = alice, tags: [NostrKit.Tag] = []) -> Event {
    World.note(second, by: author, to: [me], tags: [["e", mine.id.hex, "", "root"]] + tags)
  }

  private static func offer(_ second: Int64, by author: TestSigner) -> Event {
    author.sign(createdAt: second, kind: 1, tags: [["p", me.publicKey.hex]], content: offer)
  }

  private func book(
    from: AlertChoices.Source = .everyone, kinds: Set<AlertKind> = Set(AlertKind.allCases), told: [Alert] = []
  ) -> AlertBook {
    var book = AlertBook()
    var choices = AlertChoices()
    (choices.from, choices.kinds) = (from, kinds)
    book.choose(choices, at: 1_000)
    book.announce(told, at: 1_000)
    return book
  }

  private func news(
    _ events: [Event], book: AlertBook? = nil, seen: Event? = nil, mutes: MuteRules = .none,
    petnames: Petnames = .none
  ) async throws -> [Alert] {
    let rules = SpamRules(known: [Self.me.publicKey, Self.alice.publicKey])
    let question = NewsQuestion(
      book: book ?? self.book(), seen: seen.map { MentionsSeen(TimelineCursor($0)) }, now: 5_000,
      follows: [Self.alice.publicKey],
      spam: rules, petnames: petnames)
    return try await World.feed([Self.mine] + events, mutes: mutes).news(question)
  }

  /// All that is news stands beside each of these, so a rule that leaves out too much fails too.
  @Test func onlyNewsIsTold() async throws {
    let good = Self.reply(4_000)
    let muted = TestSigner(label: "mentions-muted")
    let deleted = Self.reply(3_000)
    let silent: [(String, [Event])] = [
      ("from before notifications were on", [Self.reply(1_000)]),
      ("by somebody muted", [Self.reply(3_100, by: muted)]),
      (
        "deleted",
        [deleted, Self.alice.sign(createdAt: 3_001, kind: 5, tags: [["e", deleted.id.hex]], content: "")]
      ),
      ("a dislike", [World.reaction(3_200, by: Self.alice, to: Self.mine, "-")]),
      ("dated later", [Self.reply(5_001)]),
      ("past its end", [Self.reply(3_300, tags: [["expiration", "5000"]])]),
      ("the account's own", [World.note(3_400, by: Self.me, to: [Self.me])]),
    ]
    let rules = World.rules(MuteItem(kind: .person, value: muted.publicKey.hex))
    for (why, events) in silent {
      #expect(try await news(events + [good], mutes: rules).map(\.event) == [good.id], "\(why)")
    }
    #expect(try await news([Self.reply(3_500), good], seen: Self.reply(3_500)).map(\.event) == [good.id])
    let told = try await news([good])
    #expect(told.map(\.kind) == [.reply])
    #expect(try await news([good], book: book(told: told)) == [], "told before")
  }

  /// The one that said it first is told, also when it was told at an earlier look.
  @Test func whatAListFoldsIsNotTold() async throws {
    let first = Self.offer(2_000, by: Self.bob)
    let copy = Self.offer(2_100, by: TestSigner(label: "mentions-copy"))
    let told = try await news([first, copy])
    #expect(told.map(\.event) == [first.id])
    #expect(try await news([first, copy], book: book(told: told)) == [])
    let friends = Self.offer(2_200, by: Self.alice)
    #expect(try await news([first, copy, friends]).map(\.event) == [friends.id, first.id])
    let counted = try await World.feed([Self.mine, first, copy])
      .newCount(after: .above(second: 1_000), now: 5_000, cap: 100)
    #expect(counted == 2, "Mentions folds nothing, and its badge counts what it shows")
  }

  /// Bob is not followed. What he answers and reposts is his own business, and what names the account is told of once.
  @Test func newPostsOfTheChosenAreTold() async throws {
    let named = World.note(4_200, by: Self.bob, to: [Self.me])
    let post = Self.bob.sign(createdAt: 4_000, kind: 1, content: "a new post")
    let taken = Self.bob.sign(createdAt: 3_900, kind: 1, content: "taken back")
    let events = [
      post, named, taken,
      Self.bob.sign(createdAt: 3_901, kind: 5, tags: [["e", taken.id.hex]], content: ""),
      Self.bob.sign(createdAt: 3_000, kind: 1, content: "from before the app was left"),
      Self.bob.sign(createdAt: 4_100, kind: 1, content: "word of the day"),
      Self.bob.sign(createdAt: 4_300, kind: 1, tags: [["e", post.id.hex, "", "root"]], content: "an answer"),
      World.repost(4_400, by: Self.bob, of: Self.mine),
      Self.bob.sign(createdAt: 5_001, kind: 1, content: "dated later"),
      Self.alice.sign(createdAt: 4_500, kind: 1, content: "followed, but not chosen"),
    ]
    var book = book(from: .follows, kinds: [])
    var choices = book.choices
    choices.people = [Self.bob.publicKey]
    book.choose(choices, at: 1_000)
    book.left(at: 3_000)
    let mutes = World.rules(MuteItem(kind: .word, value: "word of the day"))
    let told = try await news(events, book: book, mutes: mutes)
    #expect(told.map(\.event) == [named.id, post.id] && told.map(\.kind) == [.post, .post])
    #expect(told.last?.text == .text("a new post") && told.last?.post == post.id)
    book.announce([try #require(told.last)], at: 5_000)
    #expect(try await news(events, book: book, mutes: mutes).map(\.event) == [named.id])
    (choices.kinds, choices.from) = ([.mention], .everyone)
    book.choose(choices, at: 3_000)
    let both = try await news(events, book: book, mutes: mutes)
    #expect(both.filter { $0.event == named.id }.map(\.kind) == [.mention])
    let muted = World.rules(MuteItem(kind: .person, value: Self.bob.publicKey.hex))
    #expect(try await news(events, book: book, mutes: muted) == [])
  }

  @Test func theAccountChoosesKindsAndPeople() async throws {
    let profile = Self.alice.sign(createdAt: 10, kind: 0, content: #"{"display_name":"Alice"}"#)
    let events = [
      profile, Self.reply(4_000), World.note(3_000, by: Self.bob, to: [Self.me]),
      World.reaction(2_000, by: Self.alice, to: Self.mine), World.repost(1_500, by: Self.bob, of: Self.mine),
    ]
    #expect(try await news(events).map(\.kind) == [.reply, .mention, .reaction, .repost])
    #expect(try await news(events, book: book(kinds: [.reaction])).map(\.kind) == [.reaction])
    let followed = try await news(events, book: book(from: .follows))
    #expect(followed.map(\.kind) == [.reply, .reaction])
    #expect(followed.map(\.name) == ["Alice", "Alice"])
    var petnames = Petnames()
    petnames.give("Captain", to: Self.alice.publicKey)
    petnames.give("Harbour master", to: Self.bob.publicKey)
    let named = try await news(events, petnames: petnames)
    #expect(named.map(\.name) == ["Captain", "Harbour master", "Captain", "Harbour master"])
    var off = book()
    var choices = off.choices
    choices.isOn = false
    off.choose(choices, at: 1_000)
    #expect(try await news(events, book: off) == [])
  }

  /// Who wrote the post it answers is the stranger's word while that post is not stored. It is no way around a kind that
  /// is off.
  @Test func aReplyOnlyItsTagsSpeakOfIsNoWayAroundTheChoice() async throws {
    let unknown = World.note(50, by: Self.me).id.hex
    let claimed = World.note(
      4_000, by: Self.bob, to: [Self.me], tags: [["e", unknown, "", "root", Self.me.publicKey.hex]])
    let real = Self.reply(3_000)
    #expect(try await news([claimed, real], book: book(kinds: [.reply])).map(\.event) == [real.id])
    #expect(try await news([claimed, real], book: book(kinds: [.mention])).isEmpty)
    let both = try await news([claimed, real], book: book(kinds: [.reply, .mention]))
    #expect(both.map(\.event) == [claimed.id, real.id] && both.map(\.kind) == [.reply, .reply])
  }

  /// However much came since of what is switched off, a reply below it is told.
  @Test(arguments: [true, false]) func aReplyBelowManyOfAKindThatIsOffIsTold(areReactions: Bool) async throws {
    let reply = Self.reply(2_000)
    let others = (0..<510).map { number in
      areReactions
        ? World.reaction(3_000 + Int64(number), by: Self.bob, to: Self.mine)
        : World.note(3_000 + Int64(number), by: Self.bob, to: [Self.me])
    }
    #expect(try await news(others + [reply], book: book(kinds: [.reply])).map(\.event) == [reply.id])
  }

  /// What a push server's page counts: where the last ones were seen, and only those the account is told of.
  @Test func saysWhereTheLastOnesWereSeen() async throws {
    let (one, two) = (RelayURL("wss://one.example.com"), RelayURL("wss://two.example.com"))
    var store = InMemoryStore()
    func add(_ event: Event, from relays: RelayURL...) throws {
      let event = try #require(VerifiedEvent(verifying: event))
      for relay in relays { _ = store.insert([event], from: relay) }
    }
    try add(Self.mine, from: one)
    try add(Self.reply(1_000), from: one)
    try add(Self.reply(2_000, by: Self.bob), from: two)
    try add(World.reaction(3_000, by: Self.alice, to: Self.mine), from: one, two)
    var feed = MentionsFeed(store: store, account: Self.me.publicKey, mutes: .none)
    var choices = AlertChoices()
    choices.kinds.insert(.reaction)
    func last(_ limit: Int) async throws -> [Set<RelayURL>] {
      try await feed.relaysOfLast(limit, for: choices, follows: [Self.alice.publicKey], now: 5_000)
    }
    #expect(try await last(100) == [[one, two], [two], [one]])
    #expect(try await last(2) == [[one, two], [two]])
    choices.from = .follows
    #expect(try await last(100) == [[one, two], [one]])
    choices.kinds = [.reply]
    #expect(try await last(100) == [[one]])
    // Nobody chose these, and they are not among the last ones then.
    for number in 0..<510 {
      try add(World.reaction(3_100 + Int64(number), by: Self.alice, to: Self.mine), from: two)
    }
    feed = MentionsFeed(store: store, account: Self.me.publicKey, mutes: .none)
    #expect(try await last(100) == [[one]])
  }

  /// For the notifications of a push server, which are made without the store: the likeliest first, when not all fit.
  @Test func theLikeliestPeopleHaveTheirNames() async throws {
    let others = (0..<6).map { TestSigner(label: "named-\($0)") }
    let nameless = TestSigner(label: "nameless")
    let profiles = ([Self.alice, Self.bob] + others).enumerated().map { number, person in
      person.sign(createdAt: 50, kind: 0, tags: [], content: #"{"name":"Person \#(number)"}"#)
    }
    let list = Self.me.sign(
      createdAt: 60, kind: 3, tags: (others + [nameless, Self.me]).map { ["p", $0.publicKey.hex] }, content: "")
    let feed = World.feed([Self.mine, Self.reply(2_000), list] + profiles)
    var petnames = Petnames()
    petnames.give("My friend", to: others[5].publicKey)
    let all = try await feed.peopleToName(chosen: [Self.bob.publicKey], petnames: petnames, limit: 100)
    #expect(
      all.map(\.name) == [
        "Person 1", "Person 0", "My friend", "Person 6", "Person 5", "Person 4", "Person 3", "Person 2",
      ])
    let few = try await feed.peopleToName(chosen: [Self.bob.publicKey], petnames: petnames, limit: 3)
    #expect(few.map(\.person) == [Self.bob.publicKey, Self.alice.publicKey, others[5].publicKey])
  }
}
