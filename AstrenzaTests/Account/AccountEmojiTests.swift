import CoreText
import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import SyncCore
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The account's custom emoji: what the store has at once, and the sets its list names from the relays of their makers,
/// but for those the makers deleted.
@MainActor @Suite(.hangCap)
struct AccountEmojiTests {
  private static let me = TestSigner(label: "account-emoji")
  private static let maker = TestSigner(label: "account-emoji-maker")

  @Test func anEmojiIsFoundInBothLanguages() {
    let found = { EmojiPicker.found($0, among: EmojiLists(list: nil, sets: []), most: 140).map(\.content) }
    #expect(found("rocket").first == "🚀" && found("ロケット").first == "🚀" && found("fire").first == "🔥")
    #expect(found("japan").first == "🇯🇵" && found("日本").first == "🇯🇵")
    #expect(found("ねこ").prefix(2) == ["🐈", "🐱"] && found("猫").contains("🐱"))
    #expect(found("party").prefix(2) == ["🥳", "🎉"] && found("お祝い").contains("🎉"))
    #expect(found("そんな絵文字はない").isEmpty)
  }

  /// The font of the lowest iOS has each as one picture: one that it does not know falls apart into its signs, beside
  /// each other.
  @Test func everyEmojiOfTheFileIsDrawn() throws {
    let file = try #require(Bundle.main.url(forResource: "emoji", withExtension: "txt"))
    let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("# ") }
    let kinds = UnicodeEmoji.Kind.allCases.map(UnicodeEmoji.inApp.emoji)
    #expect(kinds.allSatisfy { !$0.isEmpty })
    let emoji = kinds.flatMap(\.self)
    #expect(emoji.count == lines.count && Set(emoji).count == lines.count)
    let font = UIFont.preferredFont(forTextStyle: .title1)
    func width(of emoji: some StringProtocol) -> Double {
      let text = NSAttributedString(string: String(emoji), attributes: [.font: font])
      return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
    }
    // A few couples are two glyphs over each other, one for each person: counting would not do.
    let one = width(of: "😀")
    for line in lines {
      let emoji = line.prefix { $0 != "\t" }
      #expect(abs(width(of: emoji) - one) < 0.5, "\(emoji)")
    }
  }

  @Test func theSetsTheListNamesAreAskedForOnce() async throws {
    let address = "\(EmojiLists.setKind):\(Self.maker.publicKey.hex):cats"
    let list = Self.me.sign(
      createdAt: 100, kind: EmojiLists.listKind,
      tags: [["emoji", "wave", "https://example.com/wave.png"], ["a", address]], content: "")
    let set = Self.maker.sign(
      createdAt: 100, kind: EmojiLists.setKind,
      tags: [["d", "cats"], ["title", "Cats"], ["emoji", "cat", "https://example.com/cat.png"]], content: "")
    let (backend, sync, store) = (FakeBackend(), FakeSync(), FixtureEventStore([list]))
    backend.timelineStore = store
    let writer = AccountWriter(
      account: Self.me.publicKey, activity: OwnActivityModel(account: Self.me.publicKey), backend: backend)
    await writer.attach(sync)
    await sync.setHoldQueries(true)
    let opening = Task { await writer.emoji.open() }
    await eventually { writer.emoji.lists.sections.map(\.title) == [nil] }
    store.add([set])
    await eventually { await sync.queries.count == 2 }
    await sync.finishQueries()
    await opening.value
    #expect(writer.emoji.lists.sections.map(\.title) == [nil, "Cats"])
    await writer.emoji.open()
    let asked = await sync.queries.map(\.spec).sorted { $0.kinds[0] > $1.kinds[0] }
    #expect(asked.map(\.authors) == [[Self.maker.publicKey], [Self.maker.publicKey]])
    #expect(
      asked.map(\.kinds) == [[EmojiLists.setKind], [5]] && asked.map(\.tags) == [["d": ["cats"]], ["a": [address]]])

    // Somebody else's word counts for nothing, and a set its maker made again is there again.
    func deletion(by signer: TestSigner) -> Event {
      signer.sign(createdAt: 200, kind: 5, tags: [["a", address]], content: "")
    }
    store.add([deletion(by: Self.me)])
    await writer.emoji.readLists()
    #expect(writer.emoji.lists.sections.map(\.title) == [nil, "Cats"])
    store.add([deletion(by: Self.maker)])
    await writer.emoji.readLists()
    #expect(writer.emoji.lists.sections.map(\.title) == [nil])
    store.add([Self.maker.sign(createdAt: 201, kind: EmojiLists.setKind, tags: set.tags, content: "")])
    await writer.emoji.readLists()
    #expect(writer.emoji.lists.sections.map(\.title) == [nil, "Cats"])
  }

  private static func set(_ name: String, by signer: TestSigner = maker) -> Event {
    signer.sign(
      createdAt: 100, kind: EmojiLists.setKind,
      tags: [["d", name], ["emoji", name, "https://example.com/\(name).png"]], content: "")
  }

  private static func list(naming sets: [String], at time: Int64 = 100) -> Event {
    me.sign(
      createdAt: time, kind: EmojiLists.listKind, tags: sets.map { ["a", "\(EmojiLists.address(of: set($0)))"] },
      content: "")
  }

  /// An account whose list names these sets, some of which are here.
  private struct Bed {
    let writer: AccountWriter
    let sync = FakeSync()
    let store: RecordingStore

    @MainActor init(naming sets: [String], holding held: [Event]) async {
      store = RecordingStore([list(naming: sets)] + held)
      let backend = FakeBackend()
      backend.timelineStore = store
      writer = AccountWriter(
        account: me.publicKey, activity: OwnActivityModel(account: me.publicKey), backend: backend)
      await writer.attach(sync)
      await sync.setAnswerStore(store)
    }

    @MainActor var titles: [String?] { writer.emoji.lists.sections.map(\.title) }
    @MainActor var notFound: Int { writer.emoji.notFound }
  }

  /// What the maker's relays lack is looked for where the account reads, also when the sheet is closed before that. The
  /// planner picks those relays, and a day later all is asked for again: a maker adds to a set.
  @Test func aSetThatOnlyAnOwnReadRelayHasIsFound() async {
    let bed = await Bed(naming: ["cats", "dogs"], holding: [Self.set("dogs")])
    let (sync, emoji) = (bed.sync, bed.writer.emoji)
    await sync.setOtherAnswers([FakeSync.QueryAnswer(), FakeSync.QueryAnswer(), .init(events: [Self.set("cats")])])
    await sync.setHoldQueries(true)
    let sheet = Task { await emoji.open() }
    await eventually { await sync.heldQueryCount == 2 }
    sheet.cancel()
    await sync.finishQueries()
    await eventually { bed.titles == ["cats", "dogs"] }
    await emoji.open()
    let asked = await sync.queries.map(\.spec)
    #expect(asked.map(\.asksOwnRelays) == [false, false, true] && asked.allSatisfy { $0.relays == nil })
    #expect(asked.last?.tags == ["d": ["cats"]] && bed.notFound == 0)

    await emoji.open(at: Date.now + 23 * 3600)
    #expect(await sync.queries.count == 3)
    await emoji.open(at: Date.now + 25 * 3600)
    #expect(await sync.queries.count == 5)
  }

  /// A relay that answers late has a newer list than the one the open sheet shows. A set the account made may be on any
  /// of its relays.
  @Test func aNewerListShowsInTheOpenSheet() async {
    let bed = await Bed(naming: ["cats"], holding: [Self.set("cats")])
    let (sync, emoji) = (bed.sync, bed.writer.emoji)
    await emoji.open()
    #expect(emoji.lists.listedAt == 100)
    let own = Self.set("own", by: Self.me)
    let addresses = [Self.set("cats"), own].map { "\(EmojiLists.address(of: $0))" }
    let newer = Self.me.sign(
      createdAt: 200, kind: EmojiLists.listKind, tags: addresses.map { ["a", $0] }, content: "")
    bed.store.add([newer])
    await sync.setOtherAnswers([FakeSync.QueryAnswer(events: [own])])
    emoji.listChanged()
    await eventually { bed.titles == ["cats", "own"] }
    #expect(emoji.lists.listedAt == 200)
    #expect(await sync.queries.map(\.spec.asksEveryOwnRelay) == [false, false, true, true])
  }

  /// Another app changed the list while this one was running: the sheet asks for it too. What comes shows, and the sets
  /// it names are asked for, while a relay says nothing yet about those of the old one.
  @Test func theSheetAsksForTheListItself() async throws {
    let bed = await Bed(naming: ["cats"], holding: ["cats", "dogs", "birds"].map { Self.set($0) })
    let (sync, emoji) = (bed.sync, bed.writer.emoji)
    await sync.setNewerEmojiList(Self.list(naming: ["cats", "dogs"], at: 200))
    await emoji.open()
    try #require(bed.titles == ["cats", "dogs"] && emoji.lists.listedAt == 200)
    #expect(await Set(sync.queries.flatMap { $0.spec.tags["d"] ?? [] }) == ["cats", "dogs"])

    let later = Date.now + 25 * 3600
    await sync.setHoldQueries(true)
    let sheet = Task { await emoji.open(at: later) }
    await eventually { await sync.heldQueryCount == 2 }
    await sync.setNewerEmojiList(Self.list(naming: ["birds"], at: 300))
    let again = Task { await emoji.open(at: later) }
    await eventually { await sync.heldQueryCount == 4 }
    #expect(bed.titles == ["birds"] && emoji.lists.listedAt == 300)
    await sync.finishQueries()
    for opened in [sheet, again] { await opened.value }
    #expect(await sync.queries.suffix(4).compactMap { $0.spec.tags["d"] } == [["cats", "dogs"], ["birds"]])
  }

  /// Nobody's silence takes a set away or says that one is gone. Once relays answered that they have it not, the sheet
  /// says so, and they are left alone for a day.
  @Test func aSilentRelayTakesNothingAway() async {
    let bed = await Bed(naming: ["cats", "gone"], holding: [Self.set("cats")])
    let (sync, emoji) = (bed.sync, bed.writer.emoji)
    let silent = QueryPartialReason.stopped(RelayURL("wss://silent.example.com"), .stalled(.unreachable))
    await sync.setOtherAnswers(Array(repeating: .init(end: .partial([silent])), count: 3))
    await emoji.open()
    #expect(bed.titles == ["cats"] && bed.notFound == 0)
    #expect(await sync.queries.count == 3)

    await emoji.open()
    #expect(bed.titles == ["cats"] && bed.notFound == 1)
    #expect(await sync.queries.count == 6)
    await emoji.open()
    #expect(await sync.queries.count == 6)
    // One that its maker deleted is not looked for in vain.
    let address = "\(EmojiLists.address(of: Self.set("gone")))"
    bed.store.add([Self.maker.sign(createdAt: 200, kind: 5, tags: [["a", address]], content: "")])
    await emoji.readLists()
    #expect(bed.notFound == 0)
  }

  /// A set from an address somebody typed, which no list names: its maker's relays are asked, then those the account reads
  /// from, and those the address names only when nobody else has it. Until then the page says where it was looked for.
  @Test func aSetIsLookedForWhereItsAddressSaysLast() async {
    let bed = await Bed(naming: [], holding: [])
    let (sync, emoji, address) = (bed.sync, bed.writer.emoji, EmojiLists.address(of: Self.set("cats")))
    let (makers, own) = (RelayURL("wss://one.example.com"), RelayURL("wss://two.example.com"))
    let named = RelayURL("wss://three.example.com")
    // The set and its deletion are asked for at the same time: either may be the first.
    await sync.setOtherAnswers([.init(answered: [makers]), .init(answered: [makers]), .init(answered: [own])])
    await emoji.look(for: address)
    #expect(await emoji.found(address) == .missing)
    #expect(emoji.remark(onMissing: address, isDeleted: false) == "Not found on one.example.com and two.example.com.")

    await sync.setOtherAnswers([.init(), .init(), .init(), .init(events: [Self.set("cats")])])
    await emoji.look(for: address, hints: [named])
    #expect(await emoji.found(address)?.set?.emoji.count == 1)
    #expect(await sync.queries.map(\.spec.relays) == [nil, nil, nil, nil, nil, nil, [named]])
    // It is here now: nobody is asked again today.
    await emoji.look(for: address, hints: [named])
    #expect(await sync.queries.count == 7)
  }

  /// With "My relays only" the second question has nobody to ask, by design. That says something of a set only when the
  /// first one was answered: relays that were silent are asked again with the sheet, and nothing is called missing.
  @Test func nobodyElseToAskIsNoAnswerWhenTheOwnRelaysWereSilent() async {
    let bed = await Bed(naming: ["gone"], holding: [])
    let (sync, emoji) = (bed.sync, bed.writer.emoji)
    let silent = QueryPartialReason.stopped(RelayURL("wss://silent.example.com"), .stalled(.unreachable))
    let nobody = FakeSync.QueryAnswer(end: .partial([.noRelay]))
    await sync.setOtherAnswers([.init(end: .partial([silent])), .init(end: .partial([silent])), nobody])
    await emoji.open()
    #expect(bed.notFound == 0)
    #expect(await sync.queries.count == 3)

    await sync.setOtherAnswers([FakeSync.QueryAnswer(), FakeSync.QueryAnswer(), nobody])
    await emoji.open()
    #expect(bed.notFound == 1)
    #expect(await sync.queries.count == 6)
    await emoji.open()
    #expect(await sync.queries.count == 6)
  }
}
