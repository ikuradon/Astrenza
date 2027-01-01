import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

/// The account's list of custom emoji (docs/spec.md, "Custom emoji"), changed on top of the newest one.
struct EmojiListDraftsTests {
  private let me = TestSigner(label: "emoji-list-me")
  private let maker = TestSigner(label: "emoji-list-maker").publicKey
  private let now: Int64 = 1_700_000_100

  private func set(_ name: String) -> EventCoordinate {
    EventCoordinate(kind: EmojiList.setKind, pubkey: maker, identifier: name)
  }

  /// Another app wrote the list: a tag nobody knows, a set this app cannot read, a list of another kind, a relay beside a
  /// set, two emoji of one name and a private part.
  private var tags: [NostrKit.Tag] {
    [
      ["a", "\(set("cats"))", "wss://old.example.com"], ["colour", "green", "", "x"],
      ["emoji", "wave", "https://example.com/1.png"], ["a", "\(set("dogs"))"], ["a", "30030:no key:birds"],
      ["emoji", "wave", "https://example.com/2.png"], ["a", "30000:\(maker.hex):friends"], ["a", "\(set("fish"))"],
      ["emoji", "not a name", "https://example.com/1.png"],
    ]
  }

  private var list: Event { me.sign(createdAt: now + 500, kind: 10_030, tags: tags, content: "a private part") }

  private func changed(_ changes: [EmojiListChange], of list: Event? = nil) -> EventDraft? {
    EventDraft.emojiList(list ?? self.list, changes, createdAt: now)
  }

  @Test func whatAnotherAppPutInSurvivesEachChange() throws {
    let relay = RelayURL("wss://relay.example.com")
    let added = try #require(changed([.add(set("frogs"), relay: relay)]))
    #expect(added.tags == tags + [["a", "\(set("frogs"))", "wss://relay.example.com"]])
    let left = try #require(changed([.leave(set("dogs"))]))
    #expect(left.tags == tags.enumerated().filter { $0.offset != 3 }.map(\.element))
    let removed = try #require(changed([.remove(picture: "https://example.com/1.png")]))
    #expect(removed.tags == tags.enumerated().filter { $0.offset != 2 }.map(\.element), "the other of that name stays")
    let all = [added, left, removed, try #require(changed([.order([set("fish"), set("cats"), set("dogs")])]))]
    #expect(all.allSatisfy { $0.kind == 10_030 && $0.content == "a private part" && $0.createdAt == now + 501 })
  }

  /// The sets change places among themselves, each with its relay. One that came meanwhile is the last, and one that
  /// another app left does not come back.
  @Test func theSetsTakeTheOrderTheyWerePutInto() throws {
    let ordered = try #require(changed([.order([set("dogs"), set("gone"), set("cats")])]))
    var expected = tags
    (expected[0], expected[3]) = (tags[3], tags[0])
    #expect(ordered.tags == expected)
  }

  @Test func whatChangesNothingIsNotWritten() {
    #expect(changed([.add(set("cats"), relay: nil)]) == nil)
    #expect(changed([.leave(set("gone")), .remove(picture: "https://example.com/3.png")]) == nil)
    #expect(changed([.order([set("cats"), set("dogs"), set("fish")])]) == nil)
    #expect(EventDraft.emojiList(nil, [.leave(set("cats"))], createdAt: now) == nil)
    #expect(
      EventDraft.emojiList(nil, [.add(set("cats"), relay: nil)], createdAt: now)?.tags == [["a", "\(set("cats"))"]])
  }
}
