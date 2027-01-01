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

  private static let unicode = UnicodeEmoji(
    file: """
      # smileys
      🥳\tpartying face|birthday|party|red hat\tパーティーの顔|お祝い|顔
      🥹\tface holding back tears|sad\t涙をこらえる顔|うれしい|顔
      😸\tgrinning cat with smiling eyes|animal|cat\tにっこり笑う猫|ネコ|猫の顔
      # animals
      🐈\tcat|pet\tネコ|動物|猫
      # food
      🍣\tsushi|food\tすし|お寿司|寿司
      # activities
      🪅\tpiñata|party\tピニャータ
      🎉\tparty popper|celebration\tクラッカー|お祝い
      # symbols
      #️⃣\tkeycap: #|keycap\t囲み数字: #|囲み数字
      ♨️\thot springs|infrared\t温泉|湯気
      # flags
      🇯🇵\tJapan|flag: Japan|flag\t日本|旗: 日本|旗
      no emoji\tword\t言葉
      """)

  @Test func theEmojiOfUnicodeStandInTheirKinds() {
    #expect(Self.unicode.emoji(of: .smileys).map(\.content) == ["🥳", "🥹", "😸"])
    #expect(Self.unicode.emoji(of: .symbols).map(\.content) == ["#️⃣", "♨️"])
    #expect(Self.unicode.emoji(of: .flags).map(\.content) == ["🇯🇵"] && Self.unicode.emoji(of: .objects).isEmpty)
    #expect(UnicodeEmoji.common.count == 21 && UnicodeEmoji.common.first == .heart)
  }

  /// Its own name counts before the words it is also known by, and a name that is just the word before a longer one.
  @Test func anEmojiIsFoundByTheWordsOfItsName() {
    func found(_ text: String) -> [String] { Self.unicode.matching(text, most: 5).map(\.content) }
    #expect(found("Cat") == ["🐈", "😸"] && found("party") == ["🥳", "🎉", "🪅"])
    #expect(found("japan") == ["🇯🇵"] && found("flag jap") == ["🇯🇵"] && found("key") == ["#️⃣"])
    // Not within a word.
    #expect(found("red") == ["🥳"] && found("tears face") == ["🥹"])
    #expect(found("pinata") == ["🪅"] && found("Piñata") == ["🪅"])
    #expect(found(" ").isEmpty && found("dog").isEmpty && Self.unicode.matching("cat", most: 1).count == 1)
  }

  /// Before and after it was converted.
  @Test func anEmojiIsFoundByItsJapaneseName() {
    func found(_ text: String) -> [String] { Self.unicode.matching(text, most: 5).map(\.content) }
    #expect(found("ねこ") == ["🐈", "😸"] && found("猫") == ["🐈", "😸"] && found("日本") == ["🇯🇵"])
    #expect(found("寿司") == ["🍣"] && found("スシ") == ["🍣"] && found("顔　うれしい") == ["🥹"])
    #expect(found("　").isEmpty && found("犬").isEmpty)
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
