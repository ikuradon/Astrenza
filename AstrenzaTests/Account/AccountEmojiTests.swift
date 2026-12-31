import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing
import TimelineSources

@testable import Astrenza

/// The account's custom emoji: what the store has at once, and the sets its list names from the relays of their makers,
/// but for those the makers deleted.
@MainActor @Suite(.hangCap)
struct AccountEmojiTests {
  private static let me = TestSigner(label: "account-emoji")
  private static let maker = TestSigner(label: "account-emoji-maker")

  /// What is typed in Japanese is looked for in the file of the app, the rest among the English names.
  @Test func anEmojiIsFoundInBothLanguages() {
    let found = { EmojiPicker.found($0, among: [], most: 140).map(\.content) }
    #expect(found("ねこ").contains("🐱") && found("猫").contains("🐱"))
    #expect(found("お祝い").first == "🎉" || found("お祝い").contains("🎉"))
    #expect(found("rocket") == ["🚀"] && found("ロケット").contains("🚀"))
    #expect(found("そんな絵文字はない").isEmpty)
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
}
