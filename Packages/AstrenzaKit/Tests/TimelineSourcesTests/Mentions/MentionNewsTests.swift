import AlertCore
import HomeTimeline
import NostrKit
import NostrTestSupport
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
    _ events: [Event], book: AlertBook? = nil, seen: Event? = nil, mutes: MuteRules = .none
  ) async throws -> [Alert] {
    let rules = SpamRules(known: [Self.me.publicKey, Self.alice.publicKey])
    let question = NewsQuestion(
      book: book ?? self.book(), seen: seen.map { TimelineCursor($0) }, now: 5_000, follows: [Self.alice.publicKey],
      spam: rules)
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
    var off = book()
    var choices = off.choices
    choices.isOn = false
    off.choose(choices, at: 1_000)
    #expect(try await news(events, book: off) == [])
  }
}
