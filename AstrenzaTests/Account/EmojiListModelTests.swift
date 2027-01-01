import AccountKeys
import Compose
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// What the user changes in the account's list of custom emoji (docs/spec.md, "Custom emoji"): it never loses what
/// another app or another device put into it.
@MainActor @Suite(.hangCap)
struct EmojiListModelTests {
  nonisolated private static let maker = TestSigner(label: "emoji-list-maker").publicKey
  private static let picture = "https://example.com/wave.png"

  private let base = AccountWriterTests()
  private var sync: FakeSync { base.sync }

  private static func address(_ name: String) -> EventCoordinate {
    EventCoordinate(kind: EmojiList.setKind, pubkey: maker, identifier: name)
  }

  private static func tag(_ name: String) -> NostrKit.Tag { ["a", "\(address(name))"] }

  private func list(_ tags: [NostrKit.Tag], at time: Int64) -> Event {
    AccountWriterTests.signer.sign(
      createdAt: time, kind: EmojiList.kind, tags: tags, content: "sealed by another app")
  }

  /// The account's writer, whose store takes what the relays and the account itself send, as the sync's does.
  private func writer(holding list: Event) async throws -> AccountWriter {
    let writer = try await base.writer()
    base.store.add([list])
    await writer.emoji.readLists()
    return writer
  }

  private func relaysHave(_ list: Event) async {
    await sync.setNewest(.emoji, .newest(list))
    base.store.add([list])
  }

  /// The relays are silent: nothing is written over a list that was not read, and the set that was left stands there
  /// again. Without the page, which says why, the app does.
  @Test func nothingIsWrittenOverAListThatWasNotRead() async throws {
    let writer = try await writer(holding: list([Self.tag("sea"), Self.tag("pets")], at: 1_700_000_050))
    let model = writer.emojiList
    model.opened()
    await model.change(.leave(Self.address("sea")))
    #expect(model.problem == .newestUnknown(.emoji, silent: []) && writer.problem == nil)
    #expect(await sync.published.isEmpty)
    #expect(model.sets.map(\.address) == [Self.address("sea"), Self.address("pets")])
    model.closed()
    await model.change(.order([Self.address("pets"), Self.address("sea")]))
    #expect(writer.problem == .newestUnknown(.emoji, silent: []) && model.waiting.isEmpty)
  }

  /// Another device wrote a newer list meanwhile, with what this app does not know: each change goes on from that one,
  /// and the relay named for a new set is where its maker writes.
  @Test func whatAnotherAppPutInSurvivesEachChange() async throws {
    let writer = try await writer(holding: list([Self.tag("sea")], at: 1_700_000_050))
    let model = writer.emojiList
    let (strange, single): (NostrKit.Tag, NostrKit.Tag) = (["x", "?", "kept"], ["emoji", "wave", Self.picture])
    let foreign: NostrKit.Tag = ["a", "30000:\(Self.maker.hex):people"]
    await relaysHave(list([strange, Self.tag("sea"), single, foreign, Self.tag("pets")], at: 1_700_000_090))
    await sync.setRelayHint(for: Self.maker, RelayURL("wss://maker.example.com"))

    await model.change(.add(Self.address("new"), relay: nil))
    let added: NostrKit.Tag = ["a", "\(Self.address("new"))", "wss://maker.example.com"]
    let first = try #require(await sync.published.last)
    #expect(first.tags == [strange, Self.tag("sea"), single, foreign, Self.tag("pets"), added])
    await relaysHave(first)
    await model.change(.order(["pets", "new", "sea"].map(Self.address)))
    let second = try #require(await sync.published.last)
    #expect(second.tags == [strange, Self.tag("pets"), single, foreign, added, Self.tag("sea")])
    await relaysHave(second)
    await model.change(.remove(picture: Self.picture))
    await relaysHave(try #require(await sync.published.last))
    await model.change(.leave(Self.address("pets")))
    let last = try #require(await sync.published.last)
    #expect(last.tags == [strange, foreign, added, Self.tag("sea")])
    #expect(await sync.published.allSatisfy { $0.content == "sealed by another app" })
    #expect(model.problem == nil && writer.problem == nil)
  }

  /// A reaction with somebody's emoji, under an opened post, opens the set it is from, which goes into the list from
  /// there.
  @Test func aReactionLeadsToItsSetWhichIsAdded() async throws {
    let sea = Self.address("sea")
    let post = AccountWriterTests.post
    let reaction = TestSigner(label: "emoji-list-fan").sign(
      createdAt: 1_700_000_010, kind: 7, tags: [["e", post.id.hex], ["emoji", "wave", Self.picture, "\(sea)"]],
      content: ":wave:")
    let store = RecordingStore([post, reaction])
    base.backend.timelineStore = store
    try base.backend.keys.save(AccountWriterTests.signer.accountKey, for: AccountWriterTests.account)
    let session = try AccountSession(account: AccountWriterTests.account, backend: base.backend)
    await session.start()
    let sync = try #require(base.backend.lastSync)
    await sync.setAnswerStore(store)
    await sync.setNewest(.emoji, .none)
    let detail = PostDetailModel(session: session, post: post.id)
    let run = Task { await detail.run() }
    defer { run.cancel() }
    await eventually { detail.source.reactions.shown(on: post.id).chips.first?.set != nil }
    let set = try #require(detail.source.reactions.shown(on: post.id).chips.first?.set)
    detail.rows.perform(.conversation(.showEmojiSet(set)))
    #expect(session.writer.showingEmojiSet?.set == sea)

    let model = session.writer.emojiList
    #expect(!model.has(set))
    await model.change(.add(set, relay: nil))
    let written = try #require(await sync.published.last)
    #expect(written.kind == EmojiList.kind && written.tags.filter { $0.name == "a" }.map(\.value) == ["\(sea)"])
    store.add([written])
    await session.writer.emoji.readLists()
    #expect(model.has(set))
  }

  /// What is changed while "Edit" is on shows at once, and is one new list when it is turned off.
  @Test func anEditIsOneChange() async throws {
    let writer = try await writer(holding: list([], at: 1_700_000_050))
    let model = writer.emojiList
    await relaysHave(list(["a", "b", "c", "d"].map(Self.tag), at: 1_700_000_090))
    await writer.emoji.readLists()
    await model.edits(true)
    await model.change(.order(["d", "a", "b", "c"].map(Self.address)))
    await model.change(.leave(Self.address("b")))
    await model.change(.order(["d", "c", "a"].map(Self.address)))
    #expect(await sync.published.isEmpty)
    #expect(model.sets.map(\.address) == ["d", "c", "a"].map(Self.address))
    await model.edits(false)
    #expect(await sync.published.map(\.tags) == [["d", "c", "a"].map(Self.tag)])
  }

  /// Only the address of a set is one, and of the relays it names a few are kept.
  @Test func onlyTheAddressOfASetIsTaken() throws {
    let relays = (1...5).map { "wss://relay.example.com/\($0)" }
    func typed(_ coordinate: EventCoordinate) throws -> EmojiSetAddress? {
      let address = try NIP19Entity.naddr(AddressPointer(coordinate: coordinate, relays: relays)).bech32()
      return EmojiSetAddress(typed: " \(address)\n")
    }
    let set = try #require(try typed(Self.address("sea")))
    #expect(set.set == Self.address("sea") && set.hints.count == 3)
    #expect(try typed(EventCoordinate(kind: 30_000, pubkey: Self.maker, identifier: "people")) == nil)
    #expect(EmojiSetAddress(typed: "") == nil && EmojiSetAddress(typed: "naddr1") == nil)
  }
}
