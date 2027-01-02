import AccountKeys
import Compose
import DirectMessages
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import Sync
import SyncCore
import Synchronization
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Where messages are asked for, and what of them shows and counts (docs/spec.md, "Direct messages").
@MainActor @Suite(.hangCap)
struct MessagesModelTests {
  typealias World = MessagesHarness
  static let day = World.day

  func follow(_ person: TestSigner, in world: World) {
    world.session.ownActivity.apply([
      world.me.sign(createdAt: World.now, kind: 3, tags: [["p", person.publicKey.hex]], content: "")
    ])
  }

  /// A wrap says it is up to two days older than it is, and its writer's app may try to send it for three more: the
  /// second look asks for those five days before the first one again. Only the relays the account named are asked for it.
  @Test func theRelaysForMessagesAreAskedAgainForTheDaysBefore() async throws {
    let world = try World()
    follow(world.alice, in: world)
    let sync = try await world.launch()
    await World.holds([try await world.wrap("first", from: world.alice, sent: 7_200)], sync, on: World.inbox)
    let task = await world.running(sync)
    defer { task.cancel() }
    #expect(world.texts == ["first"] && world.model.unread == 0, "nobody starts with what they got before as new")

    world.pass(60)
    let late = try await world.wrap("second", from: world.alice, sent: -30, dated: 5 * Self.day - 60)
    await World.holds([late], sync, on: World.inbox)
    await world.model.look(.recent)
    await world.model.openedAll()
    #expect(world.texts == ["second"] && world.model.unread == 1)
    let asked = await sync.queries.map(\.spec).filter { $0.kinds == [1059] }
    #expect(Set(asked.compactMap { $0.relays?.first }) == [World.inbox])
    #expect(asked.last?.since == World.now - 5 * Self.day + 1)
    #expect(asked.allSatisfy { $0.tags == ["p": [world.me.publicKey.hex]] && $0.authors.isEmpty })
  }

  /// Without a list of its own the account's read relays are asked, and the tab says that nobody can reach it only once
  /// its relays said that there is no list.
  @Test(arguments: [true, false]) func withoutAListTheReadRelaysAreAsked(relaysAnswer: Bool) async throws {
    let world = try World(namesInbox: false)
    follow(world.alice, in: world)
    let sync = try await world.launch()
    if relaysAnswer { await sync.setNewest(.messageRelays, .none) }
    await World.holds([try await world.wrap("hello", from: world.alice, sent: 60)], sync, on: World.reads)
    let task = await world.running(sync)
    defer { task.cancel() }
    await eventually { await sync.asked.contains(.messageRelays) }
    await sync.statesSettled()
    #expect(world.texts == ["hello"])
    #expect(world.model.reach == (relaysAnswer ? .nowhere : .unknown))

    // It names a relay now, here or with another app: that one is asked at once.
    let list = world.list(of: world.me, World.inbox)
    await World.holds([try await world.wrap("moved", from: world.alice, sent: 30)], sync, on: World.inbox)
    await sync.store([list])
    await eventually { world.texts == ["moved"] }
    #expect(world.model.reach == .relays([World.inbox]))
  }

  /// A stranger's message waits under Requests without a badge, until the account follows them or wrote to them.
  @Test func aStrangersMessageIsARequest() async throws {
    let world = try World()
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    world.pass(100)
    await sync.store([
      try await world.wrap("from alice", from: world.alice, sent: -50),
      try await world.wrap("from bob", from: world.bob, sent: -40),
    ])
    await world.model.openedAll()
    #expect(world.model.requests.map(\.last.text) == ["from alice", "from bob"])
    #expect(world.model.conversations.isEmpty && world.model.unread == 0)

    follow(world.bob, in: world)
    #expect(world.texts == ["from bob"] && world.model.unread == 1)
    // Answered with another device.
    await sync.store([try await world.wrap("answer", from: world.me, sent: -60)])
    await world.model.openedAll()
    #expect(world.texts == ["answer", "from bob"] && world.model.requests.isEmpty)
  }

  /// A stranger names somebody the account follows as the other person of a group: that alone does not bring it among the
  /// conversations. A word of that person does.
  @Test func aGroupIsARequestUntilSomebodyFollowedWritesInIt() async throws {
    let world = try World()
    follow(world.bob, in: world)
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    world.pass(100)
    await sync.store([try await world.wrap("look here", from: world.alice, to: [world.bob], sent: -50)])
    await world.model.openedAll()
    #expect(world.model.requests.map(\.last.text) == ["look here"])
    #expect(world.model.conversations.isEmpty && world.model.unread == 0)
    await sync.store([try await world.wrap("I am here too", from: world.bob, to: [world.alice], sent: -60)])
    await world.model.openedAll()
    #expect(world.texts == ["I am here too"] && world.model.requests.isEmpty)
  }

  /// The old kind comes from where the account reads, and what it wrote itself from where it writes.
  @Test func messagesOfTheOldKindAreInTheSameConversation() async throws {
    let world = try World()
    let sync = try await world.launch()
    let received = try world.alice.oldMessage("old question", to: world.me.publicKey, createdAt: World.now - 500)
    let written = try world.me.oldMessage("old answer", to: world.alice.publicKey, createdAt: World.now - 400)
    await World.holds([received], sync, on: World.reads)
    await World.holds([written], sync, on: World.writes)
    await World.holds([try await world.wrap("new", from: world.alice, sent: 300)], sync, on: World.inbox)
    let task = await world.running(sync)
    defer { task.cancel() }
    let me = world.me.publicKey
    await eventually { await world.model.box?.summaries(without: []).first?.writers.contains(me) == true }
    let conversation = Conversation([world.alice.publicKey], without: world.me.publicKey)
    let page = try await world.model.box?.messages(of: conversation, newest: 10, without: [])
    #expect(page?.messages.map(\.text) == ["old question", "old answer", "new"])
    #expect(page?.messages.map(\.isOld) == [true, true, false])
  }

  /// "My relays only": the relays the account only writes to are not read, also not for its own old messages.
  @Test func withMyRelaysOnlyTheWriteRelaysAreNotAsked() async throws {
    let world = try World()
    var settings = SyncSettings()
    settings.mode = .ownRelays
    try await world.session.apply(settings)
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    let old = await sync.queries.map(\.spec).filter { $0.kinds == [4] }
    #expect(Set(old.compactMap { $0.relays?.first }) == [World.reads])
    #expect(old.contains { $0.authors == [world.me.publicKey] })
  }

  /// Older ones come stretch by stretch, down to the first.
  @Test func olderMessagesLoadUntilThereIsNone() async throws {
    let world = try World()
    follow(world.alice, in: world)
    follow(world.bob, in: world)
    let sync = try await world.launch()
    await World.holds(
      [
        try await world.wrap("recent", from: world.alice, sent: 60),
        try await world.wrap("last year", from: world.bob, sent: 300 * Self.day),
      ], sync, on: World.inbox)
    let task = await world.running(sync)
    defer { task.cancel() }
    #expect(world.texts == ["recent"] && world.model.end == .more)
    world.session.ownActivity.apply([
      world.me.sign(
        createdAt: World.now + 1, kind: 3, tags: [world.alice, world.bob].map { ["p", $0.publicKey.hex] }, content: "")
    ])
    await world.model.loadOlder()
    #expect(world.texts == ["recent", "last year"])
    for _ in 0..<5 where world.model.end != .exhausted { await world.model.loadOlder() }
    #expect(world.model.end == .exhausted)
  }

  /// A locked device keeps the vault's key: the messages come once it is unlocked.
  @Test func aLockedDeviceIsAskedAgain() async throws {
    let world = try World()
    follow(world.alice, in: world)
    try world.keep([try await world.wrap("waiting", from: world.alice, sent: 60)])
    let sync = try await world.launch()
    world.backend.failMessages = true
    await world.model.run()
    #expect(world.model.problem != nil && !world.model.isLoaded)
    world.backend.failMessages = false
    world.model.appBecameActive()
    await eventually { world.texts == ["waiting"] }
    #expect(world.model.problem == nil)
    await sync.stop()
  }

  @Test func whatMutedPeopleWriteLeaves() async throws {
    let world = try World()
    follow(world.alice, in: world)
    try world.keep([try await world.wrap("hello", from: world.alice, sent: 60)])
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    #expect(world.texts == ["hello"])
    await world.session.mutes.load()
    #expect(try world.session.mutes.mute(.person, world.alice.publicKey.hex, for: .forGood))
    await world.model.refresh()
    #expect(world.model.summaries.isEmpty)
  }

  /// It shows at once, waits, and is sent once a relay of the person took it; the account's own copy goes after it.
  /// Nothing of it is among the posts Settings lists as not sent.
  @Test func aMessageIsSentToWhereThePersonTakesThem() async throws {
    let world = try World()
    let sync = try await world.launch()
    let (alice, me) = (world.alice.publicKey, world.me.publicKey)
    await sync.setMessageRelays(of: alice, [World.reads])
    let task = await world.running(sync)
    defer { task.cancel() }
    let conversation = Conversation([alice], without: me)
    #expect(await world.model.send("hello", to: conversation))
    #expect(world.texts == ["hello"])
    await eventually { (try? world.store.outbox(account: me).count) == 1 }
    #expect(world.model.conversations.first?.last.delivery == .waiting)
    #expect(world.session.writer.unsent.isEmpty)

    try await sync.finishWraps(for: alice, refused: true)
    await eventually { world.model.conversations.first?.hasFailed == true }
    #expect(world.session.writer.notSent.isEmpty)

    try await sync.finishWraps(for: alice)
    await eventually { world.model.conversations.first?.last.delivery == .sent }
    await eventually {
      (try? world.store.outbox(account: me))?.compactMap { MessageRoutes.receiver(of: $0.event) } == [me]
    }
  }

  /// Written right before the account is left: leaving waits until the outbox has it, and sends it from there.
  @Test func aMessageWrittenRightBeforeASwitchIsWithTheOutbox() async throws {
    let world = try World()
    let sync = try await world.launch()
    let alice = world.alice.publicKey
    await sync.setMessageRelays(of: alice, [World.reads])
    let tabs = AccountTabsModel(session: world.session)
    let task = Task { await tabs.messages.run() }
    defer { task.cancel() }
    await eventually { tabs.messages.isReady && tabs.messages.isLoaded }
    await sync.setHoldLookUps(true)
    #expect(await tabs.messages.send("hello", to: Conversation([alice], without: world.me.publicKey)))
    var hasLeft = false
    let leaving = Task {
      await tabs.leave()
      hasLeft = true
    }
    await eventually { await !sync.heldLookUps.isEmpty }
    #expect(!hasLeft)
    await sync.releaseLookUps()
    await leaving.value
    let outbox = try world.store.outbox(account: world.me.publicKey)
    #expect(outbox.map { MessageRoutes.receiver(of: $0.event) } == [alice])
    #expect(tabs.messages.box == nil)
  }

  /// The account is left while its messages are being opened: that ends, and what a late screen still gives the old box
  /// does not get beside what the next one keeps.
  @Test func nothingIsWrittenOnceTheAccountIsLeft() async throws {
    let world = try World()
    try world.keep([try await world.wrap("waiting", from: world.alice, sent: 60)])
    let keys = SlowKeys(account: world.me.publicKey)
    world.backend.keys = keys
    let sync = try await world.launch()
    let task = Task { await world.model.run() }
    defer { task.cancel() }
    await eventually { keys.asked.withLock { $0 } > 0 }
    let box = try #require(world.model.box)
    await world.model.close(isLeft: true)
    let conversation = Conversation([world.alice.publicKey], without: world.me.publicKey)
    await #expect(throws: (any Error).self) { try await box.saveDraft("late", of: conversation) }
    #expect(try world.store.unopenedMessages(account: world.me.publicKey, limit: 10).count == 1)
    await world.model.run()
    #expect(world.model.box == nil && world.model.summaries.isEmpty)
    await sync.stop()
  }

  /// Without the private key no relay is asked and nothing is written. Taking the key away takes what was read with it
  /// off the screens and off the device, and with the key it is read again.
  @Test func withoutTheKeyThereAreNoMessages() async throws {
    let world = try World()
    follow(world.alice, in: world)
    let me = world.me.publicKey
    let sync = try await world.launch()
    await World.holds([try await world.wrap("hello", from: world.alice, sent: 60)], sync, on: World.inbox)
    let task = await world.running(sync)
    let screen = ConversationModel(Conversation([world.alice.publicKey], without: me), messages: world.model)
    await screen.read()
    #expect(world.texts == ["hello"] && screen.shown.map(\.text) == ["hello"])
    let sealed = try world.backend.vaults.vault(for: me).seal(Data("text".utf8), as: "name")

    try await world.session.writer.removeKey()
    task.cancel()
    await screen.read()
    #expect(world.model.summaries.isEmpty && screen.shown.isEmpty)
    #expect(world.backend.vaults.vault(for: me).open(sealed, as: "name") == nil)
    #expect(try world.store.sealedMessages(after: nil, limit: 10).isEmpty)

    func asked() async -> Int { await sync.queries.count { [4, 1059].contains($0.spec.kinds.first) } }
    let before = await asked()
    let without = Task { await world.model.run() }
    await world.model.look(.deep)
    #expect(await asked() == before && world.model.box == nil)
    #expect(await !world.model.send("hello", to: screen.conversation))
    #expect(world.session.writer.problem == .readOnly)

    without.cancel()
    try await world.session.writer.addKey(world.me.accountKey)
    let again = await world.running(sync)
    defer { again.cancel() }
    #expect(world.texts == ["hello"])
  }
}

/// A key held by something that takes its time, as another app may.
private final class SlowKeys: AccountKeyStore {
  private struct Slow: AccountSigner {
    let publicKey: PublicKey
    let keys: SlowKeys

    private func wait() async throws -> Never {
      keys.asked.withLock { $0 += 1 }
      try await Task.sleep(for: .seconds(3_600))
      throw CancellationError()
    }

    func sign(_ draft: EventDraft) async throws -> Event { try await wait() }
    func decryptOwn(_ payload: String) async throws -> String { try await wait() }
    func encrypt(_ text: String, to person: PublicKey) async throws -> String { try await wait() }
    func decrypt(_ payload: String, from person: PublicKey) async throws -> String { try await wait() }
  }

  let asked = Mutex(0)
  private let account: PublicKey

  init(account: PublicKey) { self.account = account }

  func hasKey(for account: PublicKey) -> Bool { account == self.account }
  func signer(for account: PublicKey) -> (any AccountSigner)? { Slow(publicKey: account, keys: self) }
  func save(_ key: SecretKey, for account: PublicKey) {}
  func remove(for account: PublicKey) {}
}
