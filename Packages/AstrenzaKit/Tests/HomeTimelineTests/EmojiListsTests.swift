import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing

/// The account's own custom emoji: its list (kind 10030) and the sets that names (kind 30030).
struct EmojiListsTests {
  private static let me = TestSigner(label: "emoji-me")
  private static let maker = TestSigner(label: "emoji-maker")

  private static func set(_ name: String, _ second: Int64, _ emoji: [String], title: String? = nil) -> Event {
    maker.sign(
      createdAt: second, kind: EmojiLists.setKind,
      tags: [["d", name]] + (title.map { [["title", $0]] } ?? []) + emoji.map(Self.emoji), content: "")
  }

  private static func emoji(_ name: String) -> NostrKit.Tag { ["emoji", name, "https://example.com/\(name).png"] }
  private static func address(_ name: String) -> String { "30030:\(maker.publicKey.hex):\(name)" }

  @Test func theListsEmojiComeBeforeThoseOfTheSetsItNames() {
    let list = Self.me.sign(
      createdAt: 100, kind: EmojiLists.listKind,
      tags: [
        ["a", Self.address("cats")], Self.emoji("wave"), ["a", Self.address("cats")], ["a", "30023:x:y"],
        ["a", Self.address("gone")], ["a", Self.address("plain")],
      ], content: "")
    #expect(EmojiLists.sets(in: list).map(\.identifier) == ["cats", "gone", "plain"])
    let sets = [
      Self.set("cats", 200, ["cat", "wave"], title: "Many\n cats"), Self.set("cats", 150, ["old"]),
      Self.set("plain", 100, ["dot"]), Self.set("other", 100, ["other"]),
    ]
    let lists = EmojiLists(list: list, sets: sets)
    #expect(lists.sections.map(\.title) == [nil, "Many cats", "plain"])
    #expect(lists.sections.map { $0.emoji.map(\.content) } == [[":wave:"], [":cat:"], [":dot:"]])
    // Whoever reads the reaction finds the set by it.
    #expect(
      lists.sections[1].emoji[0].custom?.tag == ["emoji", "cat", "https://example.com/cat.png", Self.address("cats")])
  }

  @Test func anEmojiIsFoundByTheWordsOfItsName() {
    #expect(EmojiNames.matching("Party pop", most: 5).map(\.content) == ["🎉"])
    #expect(EmojiNames.matching("red", most: 200).contains { $0.content == "🧧" })
    #expect(EmojiNames.matching(" ", most: 5).isEmpty && EmojiNames.matching("cat", most: 3).count == 3)
    #expect(EmojiNames.common.count == 21 && EmojiNames.common.first == .heart)
  }

  /// Before and after it was converted, and the emoji of just that name before those that have it in theirs.
  @Test func anEmojiIsFoundByItsJapaneseName() {
    let names = JapaneseEmojiNames(
      file: "🥹\t涙をこらえる顔|うれしい|顔\n😸\tにっこり笑う猫|ネコ|猫の顔\n🐈\tネコ|動物|猫\n🍣\tすし|お寿司|寿司\n")
    #expect(names.matching("猫", most: 5).map(\.content) == ["🐈", "😸"])
    #expect(names.matching("ねこ", most: 1).map(\.content) == ["😸"])
    #expect(names.matching("寿司", most: 5).map(\.content) == ["🍣"] && names.matching("スシ", most: 5).count == 1)
    #expect(names.matching("顔　うれしい", most: 5).map(\.content) == ["🥹"])
    #expect(names.matching("　", most: 5).isEmpty && names.matching("犬", most: 5).isEmpty)
  }

  @Test func aPictureThatMayNotBeLoadedIsLeftOut() {
    let list = Self.me.sign(
      createdAt: 100, kind: EmojiLists.listKind, tags: [["emoji", "bad", "http://bad"], Self.emoji("wave")], content: ""
    )
    let lists = EmojiLists(list: list, sets: []) { $0.hasPrefix("https") }
    #expect(lists.sections.flatMap(\.emoji).map(\.content) == [":wave:"])
    #expect(EmojiLists(list: nil, sets: []).sections.isEmpty)
  }
}
