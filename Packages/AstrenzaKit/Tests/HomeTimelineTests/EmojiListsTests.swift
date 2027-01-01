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
    #expect(lists.sections.map { $0.emoji.map(\.content) } == [[":wave:"], [":cat:", ":wave:"], [":dot:"]])
    #expect(lists.emojiCount == 4 && lists.setCount == 2)
    // Whoever reads the reaction finds the set by it.
    #expect(
      lists.sections[1].emoji[0].custom?.tag == ["emoji", "cat", "https://example.com/cat.png", Self.address("cats")])
  }

  /// No set of a long list goes missing, up to where a search would get slow, and one of anybody's takes no more than its
  /// part of the room.
  @Test func manySetsWithManyEmojiAllShow() {
    let sizes = [400, 1_200] + Array(repeating: 100, count: 60)
    let sets = sizes.enumerated().map { number, size in
      Self.set("set-\(number)", 100, (0..<size).map { "e\(number)_\($0)" })
    }
    let names = sizes.indices.map { ["a", Self.address("set-\($0)")] as NostrKit.Tag }
    let lists = EmojiLists(list: Self.me.sign(createdAt: 100, kind: 10_030, tags: names, content: ""), sets: sets)
    #expect(lists.setCount == 62 && lists.emojiCount == 400 + 1_000 + 6_000)
    #expect(lists.sections[1].emoji.count == 1_000)
    #expect(lists.matching("e61_99", most: 5).map(\.content) == [":e61_99:"])
  }

  /// A page shows every set of the list in the list's order, also one that is not here. Over the total a set offers what
  /// there is room for, or nothing.
  @Test func everySetOfTheListHasItsPlace() {
    let sizes = Array(repeating: 1_000, count: 9) + [990, 20, 3]
    let sets = sizes.enumerated().map { number, size in
      Self.set("set-\(number)", 100, (0..<size).map { "e\(number)_\($0)" }, title: "Set \(number)")
    }
    let places = ["gone"] + sizes.indices.map { "set-\($0)" } + ["also-gone"]
    let list = Self.me.sign(
      createdAt: 100, kind: 10_030, tags: [Self.emoji("wave")] + places.map { ["a", Self.address($0)] },
      content: "a private part")
    let lists = EmojiLists(list: list, sets: sets.reversed())
    #expect(lists.named.map(\.address.identifier) == places && lists.hasPrivatePart)
    #expect(lists.named.first?.kept == nil && lists.named.last?.kept == nil)
    let kept = lists.named.compactMap(\.kept)
    #expect(kept.map(\.count) == sizes && kept.map(\.offered) == Array(sizes.prefix(10)) + [9, 0])
    #expect(kept[10].title == "Set 10" && kept[10].first.first?.content == ":e10_0:" && kept[10].first.count == 8)
    #expect(lists.emojiCount == 10_000 && lists.sections.count == 12)
  }

  /// Among many whose names contain the word, the emoji that is called just that comes first.
  @Test func theOwnEmojiAreFoundByTheirNames() {
    let list = Self.me.sign(
      createdAt: 100, kind: EmojiLists.listKind,
      tags: ["happy_cat", "Cat_wave", "dog", "CAT", "cats"].map(Self.emoji), content: "")
    let lists = EmojiLists(list: list, sets: [])
    #expect(lists.matching("cat", most: 5).map(\.content) == [":CAT:", ":Cat_wave:", ":cats:", ":happy_cat:"])
    #expect(lists.matching("Cat", most: 2).map(\.content) == [":CAT:", ":Cat_wave:"])
    #expect(lists.matching("猫", most: 5).isEmpty && lists.matching("", most: 5).isEmpty)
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
