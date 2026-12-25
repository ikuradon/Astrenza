import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing
import TimelineSources

@testable import Astrenza

/// The account's custom emoji: what the store has at once, and the sets its list names from the relays of their makers.
@MainActor @Suite(.hangCap)
struct AccountEmojiTests {
  private static let me = TestSigner(label: "account-emoji")
  private static let maker = TestSigner(label: "account-emoji-maker")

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
    await eventually { await !sync.queries.isEmpty }
    await sync.finishQueries()
    await opening.value
    #expect(writer.emoji.lists.sections.map(\.title) == [nil, "Cats"])
    await writer.emoji.open()
    let asked = await sync.queries.map(\.spec)
    #expect(asked.count == 1 && asked.first?.authors == [Self.maker.publicKey])
    #expect(asked.first?.kinds == [EmojiLists.setKind] && asked.first?.tags == ["d": ["cats"]])
  }
}
