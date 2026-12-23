import Compose
import DirectMessages
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Where messages are asked for, and what of them shows and counts (docs/spec.md, "Direct messages").
@MainActor @Suite(.hangCap)
struct MessagesModelTests {
  typealias World = MessagesHarness
  static let day = World.day

  private func follow(_ person: TestSigner, in world: World) {
    world.session.ownActivity.apply([
      world.me.sign(createdAt: World.now, kind: 3, tags: [["p", person.publicKey.hex]], content: "")
    ])
  }

  /// A wrap says it is up to two days older than it is, and may come late: the second look asks for the days before the
  /// first one again. Only the relays the account named are asked for it.
  @Test func theRelaysForMessagesAreAskedAgainForTheDaysBefore() async throws {
    let world = try World()
    follow(world.alice, in: world)
    let sync = try await world.launch()
    await World.holds([try await world.wrap("first", from: world.alice, sent: 7_200)], sync, on: World.inbox)
    let task = await world.running(sync)
    defer { task.cancel() }
    #expect(world.texts == ["first"] && world.model.unread == 0, "nobody starts with what they got before as new")

    world.pass(60)
    let late = try await world.wrap("second", from: world.alice, sent: -30, dated: 2 * Self.day)
    await World.holds([late], sync, on: World.inbox)
    await world.model.look(.recent)
    await world.model.openedAll()
    #expect(world.texts == ["second"] && world.model.unread == 1)
    let asked = await sync.queries.map(\.spec).filter { $0.kinds == [1059] }
    #expect(Set(asked.compactMap { $0.relays?.first }) == [World.inbox])
    #expect(asked.last?.since == World.now - 3 * Self.day + 1)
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
    await eventually { await world.model.box?.summaries(without: []).first?.isAnswered == true }
    let conversation = Conversation([world.alice.publicKey], without: world.me.publicKey)
    let page = try await world.model.box?.messages(of: conversation, newest: 10, without: [])
    #expect(page?.messages.map(\.text) == ["old question", "old answer", "new"])
    #expect(page?.messages.map(\.isOld) == [true, true, false])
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

  @Test func aReadOnlyAccountWritesNoMessage() async throws {
    let world = try World()
    try world.backend.keys.remove(for: world.me.publicKey)
    let sync = try await world.launch()
    let task = Task { await world.model.run() }
    defer { task.cancel() }
    await eventually { world.model.isLoaded }
    let conversation = Conversation([world.alice.publicKey], without: world.me.publicKey)
    #expect(await !world.model.send("hello", to: conversation))
    #expect(world.session.writer.problem == .readOnly && world.model.summaries.isEmpty)
    await sync.stop()
  }
}
