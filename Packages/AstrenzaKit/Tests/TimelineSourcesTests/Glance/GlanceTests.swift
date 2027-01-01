import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing

@testable import TimelineSources

/// What the cards of a long press read from the store (docs/spec.md, "Long press").
struct GlanceTests {
  private let me = TestSigner(label: "glance-me")
  private let alice = TestSigner(label: "glance-alice")
  private let bob = TestSigner(label: "glance-bob")
  private let carol = TestSigner(label: "glance-carol")

  private func store(_ events: [Event]) -> PostThreadSourceTests.SharedStore { .init(events) }

  @concurrent private func read<Value: Sendable>(_ body: @Sendable () throws -> Value) async rethrows -> Value {
    try body()
  }

  @Test func aCardSaysWhatIsStoredOfThePerson() async throws {
    let deleted = alice.sign(createdAt: 30, kind: 1, content: "gone")
    let about = "Boats, with \(try NostrURI.uri(for: .npub(bob.publicKey)))"
    let stored = store([
      alice.sign(createdAt: 10, kind: 0, content: #"{"name":"Alice","about":"\#(about)"}"#),
      bob.sign(createdAt: 9, kind: 0, content: #"{"name":"Bob"}"#),
      alice.sign(createdAt: 11, kind: 3, tags: [["p", me.publicKey.hex], ["p", bob.publicKey.hex]], content: ""),
      alice.sign(createdAt: 20, kind: 1, content: "one"), alice.sign(createdAt: 21, kind: 1, content: "two"), deleted,
      alice.sign(createdAt: 31, kind: 5, tags: [["e", deleted.id.hex]], content: ""),
      bob.sign(createdAt: 22, kind: 1, content: "not theirs"),
    ])
    let (person, stranger, account) = (alice.publicKey, carol.publicKey, me.publicKey)
    let known = try await read { try PersonGlance(of: person, for: account, in: stored) }
    #expect(known.header.profile?.name == "Alice" && known.header.about == about)
    #expect(known.header.bio.names == [bob.publicKey: "Bob"], "people it names, as far as they are stored")
    #expect(known.header.followCount == 2 && known.header.followsReader && known.posts == 2)
    let unknown = try await read { try PersonGlance(of: stranger, for: account, in: stored) }
    #expect(unknown.header == ProfileHeader(author: stranger, reader: account) && unknown.posts == 0)
  }

  /// Without what was taken back and without the muted, as the lists behind the buttons have it.
  @Test func aCardSaysWhoDidWhatWithAPost() async throws {
    let post = bob.sign(createdAt: 10, kind: 1, content: "the post")
    func act(_ kind: Int, _ second: Int64, by person: TestSigner, _ content: String = "+") -> Event {
      person.sign(createdAt: second, kind: kind, tags: [["e", post.id.hex]], content: content)
    }
    let takenBack = act(7, 23, by: bob)
    let stored = store([
      post, alice.sign(createdAt: 5, kind: 0, content: #"{"name":"Alice"}"#), act(7, 20, by: alice),
      act(7, 21, by: me), act(7, 22, by: me, "🔥"), act(7, 24, by: carol), takenBack,
      bob.sign(createdAt: 25, kind: 5, tags: [["e", takenBack.id.hex]], content: ""), act(6, 26, by: alice, ""),
      alice.sign(createdAt: 27, kind: 1, tags: [["q", post.id.hex]], content: "look at this"),
    ])
    let mutes = MuteRules(
      [MuteItem(kind: .person, value: carol.publicKey.hex)], account: me.publicKey, at: 0, version: 1)
    let id = post.id
    func glance(_ subject: PostGlance.Subject) async throws -> [PostGlance.Line] {
      try await read { try PostGlance(subject, of: id, in: stored, mutes: mutes) { _ in "key" } }.lines
    }
    let fire = try #require(ReactionEmoji("🔥"))
    #expect(
      try await glance(.reactions) == [
        .init(sign: .emoji(.heart), count: 2, names: ["key", "Alice"], others: 0),
        .init(sign: .emoji(fire), count: 1, names: ["key"], others: 0),
      ])
    #expect(
      try await glance(.reposts) == [
        .init(sign: .repost, count: 1, names: ["Alice"], others: 0),
        .init(sign: .quote, count: 1, names: ["Alice"], others: 0),
      ])
  }
}
