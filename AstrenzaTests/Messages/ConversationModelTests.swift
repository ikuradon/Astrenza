import Compose
import DirectMessages
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import Testing
import TimelineSources

@testable import Astrenza

/// A conversation on screen, and how one begins (docs/spec.md, "Direct messages").
@MainActor @Suite(.hangCap)
struct ConversationModelTests {
  /// The form of a private key, and no key.
  private static let key = "nsec1" + String(repeating: "q", count: 58)

  private func conversation(in world: MessagesHarness) -> Conversation {
    Conversation([world.alice.publicKey], without: world.me.publicKey)
  }

  /// `count` messages of the other person, one a minute, the newest a minute ago.
  private func messages(_ count: Int, in world: MessagesHarness) async throws -> [Event] {
    var events: [Event] = []
    for number in 1...count {
      events.append(
        try await world.wrap("number \(number)", from: world.alice, sent: Int64(count - number + 1) * 60))
    }
    return events
  }

  /// Nothing changes under a reader further up: what comes waits until they go down, and only then is it read.
  @Test func whatComesWaitsWhileTheReaderIsFurtherUp() async throws {
    let world = try MessagesHarness()
    try world.keep(try await messages(3, in: world))
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    let model = ConversationModel(conversation(in: world), messages: world.model)
    let screen = Task { await model.run() }
    defer { screen.cancel() }
    await eventually { model.isLoaded }
    #expect(model.shown.map(\.text) == ["number 1", "number 2", "number 3"] && !model.hasOlder)

    await model.moved(toEnd: false)
    world.pass(100)
    await sync.store([try await world.wrap("new", from: world.alice, sent: -50)])
    await world.model.openedAll()
    await model.read()
    #expect(model.held == 1 && model.shown.count == 3)
    #expect(world.model.summaries.first?.isUnread == true)

    await model.showNewest()
    #expect(model.shown.last?.text == "new" && model.held == 0 && model.jumps == 1)
    #expect(world.model.summaries.first?.isUnread == false)
    // At the bottom the next one shows at once, and never counts as new.
    await sync.store([try await world.wrap("newer", from: world.alice, sent: -60)])
    await world.model.openedAll()
    await model.read()
    #expect(model.shown.last?.text == "newer" && world.model.summaries.first?.isUnread == false)
  }

  /// A message its writer took back leaves at once under a reader at the end, and under one further up, whose text it would
  /// move, when they are down again.
  @Test func aMessageTakenBackLeavesWithoutMovingWhatIsRead() async throws {
    let world = try MessagesHarness()
    try world.keep(try await messages(3, in: world))
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    let model = ConversationModel(conversation(in: world), messages: world.model)
    let screen = Task { await model.run() }
    defer { screen.cancel() }
    await eventually { model.isLoaded }

    await sync.store([try await world.takingBack(model.shown[1].id, by: world.alice)])
    await world.model.openedAll()
    await model.read()
    #expect(model.shown.map(\.text) == ["number 1", "number 3"])

    await model.moved(toEnd: false)
    await sync.store([try await world.takingBack(model.shown[0].id, by: world.alice)])
    await world.model.openedAll()
    await model.read()
    #expect(model.shown.map(\.text) == ["number 1", "number 3"])
    await model.moved(toEnd: true)
    #expect(model.shown.map(\.text) == ["number 3"])
  }

  /// Whoever leaves the app in a conversation did not see what comes there meanwhile, so it is told of, and is read once
  /// they are back.
  @Test func whatComesWhileTheAppIsAwayIsNew() async throws {
    let world = try MessagesHarness()
    try world.keep([try await world.wrap("first", from: world.me, sent: 600)])
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    var seen = 0
    world.model.wasSeen = { seen += 1 }
    let model = ConversationModel(conversation(in: world), messages: world.model)
    let screen = Task { await model.run() }
    defer { screen.cancel() }
    await eventually { model.isLoaded && seen == 1 }

    await world.model.appLeft()
    world.pass(100)
    let wrap = try await world.wrap("while away", from: world.alice, sent: -50)
    await sync.store([wrap])
    #expect(await world.model.newMessages { false }.map(\.event) == [wrap.id])
    await model.read()
    #expect(world.model.unread == 1 && seen == 1)
    world.model.appBecameActive()
    await eventually { world.model.unread == 0 && seen == 2 }
  }

  /// Older ones go above those shown, page by page, once the list rests, and nothing shown leaves.
  @Test func olderPagesGoAboveWhatIsShown() async throws {
    let world = try MessagesHarness()
    try world.keep(try await messages(ConversationModel.page + 5, in: world))
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    let model = ConversationModel(conversation(in: world), messages: world.model)
    await model.read()
    #expect(model.shown.first?.text == "number 6" && model.hasOlder)
    await model.moved(toEnd: false)
    await model.moving(true)
    await model.showOlder()
    #expect(model.shown.count == ConversationModel.page)
    await model.moving(false)
    #expect(model.shown.count == ConversationModel.page + 5 && model.shown.first?.text == "number 1")
    #expect(!model.hasOlder && model.held == 0)
  }

  /// The conversation opens before the messages are read: the text kept for it is not lost, and shows once they are.
  @Test func aDraftOutlastsAScreenThatOpensEarly() async throws {
    let world = try MessagesHarness()
    let earlier = try world.session.messageBox()
    try await earlier.load()
    try await earlier.saveDraft("half a tho", of: conversation(in: world))
    await earlier.close()
    let model = ConversationModel(conversation(in: world), messages: world.model)
    await model.read()
    await model.keepDraft()
    let task = await world.running(try await world.launch())
    defer { task.cancel() }
    await model.keepDraft()
    await model.read()
    #expect(model.text == "half a tho")
    #expect(await world.model.box?.draft(of: model.conversation) == "half a tho")
  }

  /// What was typed is there again after leaving, and gone once it was sent. A private key is never sent nor kept.
  @Test func theTextBeingWrittenIsKeptUntilItIsSent() async throws {
    let world = try MessagesHarness()
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    let first = ConversationModel(conversation(in: world), messages: world.model)
    first.text = "half a tho"
    await first.disappeared()
    let model = ConversationModel(conversation(in: world), messages: world.model)
    let screen = Task { await model.run() }
    defer { screen.cancel() }
    await eventually { model.text == "half a tho" }

    model.text = "my key is \(Self.key)"
    await model.send()
    #expect(model.shown.isEmpty && !model.text.isEmpty && world.session.writer.problem == .refused(.containsPrivateKey))
    await model.keepDraft()
    #expect(await world.model.box?.draft(of: model.conversation).contains("nsec1") == false)

    model.text = "a whole thought"
    await model.send()
    #expect(model.shown.map(\.text) == ["a whole thought"] && model.text.isEmpty)
    #expect(await world.model.box?.draft(of: model.conversation) == "")
  }

  /// What became of a message shows where the reader is, not only at the bottom; one taken back leaves.
  @Test func whatBecameOfAMessageShowsFurtherUpToo() async throws {
    let world = try MessagesHarness()
    let sync = try await world.launch()
    await sync.setMessageRelays(of: world.alice.publicKey, [MessagesHarness.reads])
    let task = await world.running(sync)
    defer { task.cancel() }
    let model = ConversationModel(conversation(in: world), messages: world.model)
    model.text = "hello"
    await model.send()
    await model.moved(toEnd: false)
    #expect(model.shown.last?.delivery == .waiting)
    await eventually { (try? world.store.outbox(account: world.me.publicKey).count) == 1 }
    try await sync.finishWraps(for: world.alice.publicKey, refused: true)
    await eventually { world.model.summaries.first?.hasFailed == true }
    await model.read()
    let message = try #require(model.shown.last)
    #expect(message.delivery != .waiting && message.delivery != .sent)
    await world.model.discard(message.id)
    await model.read()
    #expect(model.shown.isEmpty)
  }

  // MARK: - A new one

  /// The question before the key is removed says that the drafts go with it. The conversation may still be open under
  /// another tab then, and when the same key is added again.
  @Test func aDraftGoesWithTheKeyThoughItsConversationIsStillOpen() async throws {
    let world = try MessagesHarness()
    try world.keep(try await messages(1, in: world))
    let sync = try await world.launch()
    let task = await world.running(sync)
    let model = ConversationModel(conversation(in: world), messages: world.model)
    await model.read()
    model.text = "for nobody"
    await model.disappeared()

    try await world.session.writer.removeKey()
    task.cancel()
    #expect(model.text.isEmpty && model.shown.isEmpty)
    try await world.session.writer.addKey(world.me.accountKey)
    let again = await world.running(sync)
    defer { again.cancel() }
    await model.read()
    #expect(model.text.isEmpty && model.shown.count == 1)
    await model.disappeared()
    let next = ConversationModel(conversation(in: world), messages: world.model)
    await next.read()
    #expect(next.text.isEmpty)
  }

  /// The sheet was closed while the address was still asked for: no conversation opens by itself a moment later.
  @Test func whoIsFoundAfterTheSheetWasClosedOpensNothing() async throws {
    let world = try MessagesHarness()
    world.backend.holdLookups = true
    let model = NewMessageModel(messages: world.model)
    model.text = "reader@example.com"
    let asking = Task { await model.lookUp() }
    await eventually { world.backend.heldLookupCount == 1 }
    model.close()
    world.backend.releaseLookup()
    #expect(await asking.value == nil)
  }

  @Test func aNewMessageFindsAPersonByNameKeyOrAddress() async throws {
    let world = try MessagesHarness()
    try world.keep([
      world.alice.sign(createdAt: 1, kind: 0, content: #"{"name":"Example Alice"}"#),
      world.bob.sign(createdAt: 1, kind: 0, content: #"{"name":"Example Bob"}"#),
      try await world.wrap("hello", from: world.alice, sent: 60),
    ])
    world.session.ownActivity.apply([
      world.me.sign(
        createdAt: MessagesHarness.now, kind: 3, tags: [world.alice, world.bob].map { ["p", $0.publicKey.hex] },
        content: "")
    ])
    let model = NewMessageModel(messages: world.model)
    await model.open()
    #expect(model.found.map(\.key) == [world.alice.publicKey, world.bob.publicKey])
    model.text = "bob"
    #expect(model.found.map(\.key) == [world.bob.publicKey] && !model.isAddress)

    // By the name the user gave them too, wherever messages name them.
    await world.session.writer.petnames.load()
    #expect(world.session.writer.petnames.give("Aunt Ida", to: world.bob.publicKey))
    await model.open()
    model.text = "ida"
    #expect(model.found.map(\.key) == [world.bob.publicKey] && model.found.first?.profile.publicName == "Example Bob")
    #expect(world.model.people.name(of: world.bob.publicKey) == "Aunt Ida")

    let stranger = TestSigner(label: "messages-model-stranger").publicKey
    model.text = try NIP19Entity.npub(stranger).bech32()
    #expect(model.isAddress && model.found.isEmpty)
    #expect(await model.lookUp() == stranger)
    model.text = "reader@example.com"
    #expect(await model.lookUp() == FixtureData.account)
    world.backend.nip05.answer = .failure(.nameNotFound)
    model.text = "nobody@example.com"
    #expect(await model.lookUp() == nil && model.problem != nil)
    model.text = Self.key
    #expect(model.text.isEmpty && model.problem != nil)
  }
}
