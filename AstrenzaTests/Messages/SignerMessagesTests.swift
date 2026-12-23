import Compose
import DirectMessages
import NostrKit
import NostrTestSupport
import SignerCore
import Store
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Messages of an account whose key is with a remote signer (docs/spec.md, "Direct messages"), over the app's real
/// connection to a synthetic one in this process.
@MainActor @Suite(.hangCap)
struct SignerMessagesTests {
  typealias World = MessagesHarness

  private func asked(_ method: String, in world: World) -> Int { world.signer.asked.count { $0 == method } }

  /// One that says no is asked about three messages, and about no other one until the user taps "Read messages". The tab
  /// says why nothing is there, in the signer's words. Each message is two questions, its wrap and its seal, once.
  @Test func aSignerThatSaysNoIsLeftAloneUntilTheUserWantsToRead() async throws {
    let world = try World(hasSigner: true)
    for number: Int64 in 1...5 {
      try world.keep([try await world.wrap("\(number)", from: world.alice, sent: 100 - number)])
    }
    world.signer.refuses(reads: 3)
    let sync = try await world.launch()
    let task = await world.running(sync)
    defer { task.cancel() }
    #expect(world.model.summaries.isEmpty)
    #expect(world.model.signerNotice == .refused("It says: not allowed: nip44_decrypt"))
    await world.model.look(.deep)
    await world.model.openedAll()
    #expect(asked("nip44_decrypt", in: world) == 3)
    #expect(!world.model.loadsAlone)

    await world.model.askSignerAgain()
    await world.model.openedAll()
    #expect(world.model.signerNotice == nil && !world.model.signerReads)
    let conversation = Conversation([world.alice.publicKey], without: world.me.publicKey)
    let page = try await world.model.box?.messages(of: conversation, newest: 9, without: [])
    #expect(page?.messages.map(\.text) == ["1", "2", "3", "4", "5"])
    #expect(asked("nip44_decrypt", in: world) == 3 + 2 * 5)
    await world.model.openedAll()
    #expect(asked("nip44_decrypt", in: world) == 3 + 2 * 5)
  }

  /// The signer seals it; the wrap around it is signed here, with a key made for it alone.
  @Test func whatTheAccountWritesIsSealedByTheSigner() async throws {
    let world = try World(hasSigner: true)
    let sync = try await world.launch()
    let alice = world.alice.publicKey
    await sync.setMessageRelays(of: alice, [World.reads])
    let task = await world.running(sync)
    defer { task.cancel() }
    #expect(await world.model.send("hello", to: Conversation([alice], without: world.me.publicKey)))
    await eventually { (try? world.store.outbox(account: world.me.publicKey).count) == 1 }
    let wrap = try #require(try world.store.outbox(account: world.me.publicKey).first?.event)
    #expect(try await GiftWrap.open(wrap, by: world.alice).text == "hello")
    #expect(![world.me.publicKey, FixtureSigner.own.publicKey].contains(wrap.pubkey))
    #expect(asked("nip44_encrypt", in: world) == 1 && asked("sign_event", in: world) == 1)
  }

  /// The account is left while its signer still thinks: that does not wait for it, and what it says later is kept
  /// nowhere.
  @Test func anAccountThatIsLeftWaitsForNoAnswer() async throws {
    let world = try World(hasSigner: true)
    try world.keep([try await world.wrap("late", from: world.alice, sent: 60)])
    let sync = try await world.launch()
    world.signer.isSilent(true)
    let task = Task { await world.model.run() }
    defer { task.cancel() }
    await eventually { asked("nip44_decrypt", in: world) == 1 }
    await world.model.close(isLeft: true)
    world.signer.isSilent(false)
    await world.session.stop()
    #expect(try world.store.sealedMessages(after: nil, limit: 1).isEmpty)
    #expect(try world.store.unopenedMessages(account: world.me.publicKey, limit: 9).count == 1)
    #expect(world.model.signerNotice == nil)
    await sync.stop()
  }

  /// A message written right before the switch to another account is sealed by the signer over the sender's own
  /// connection.
  @Test func aMessageLeftBehindIsSealedByTheSignerToo() async throws {
    let world = try World(hasSigner: true)
    let (alice, me) = (world.alice.publicKey, world.me.publicKey)
    let box = try world.backend.messageBox(for: me)
    try await box.load()
    try await box.write("on the way", to: Conversation([alice], without: me))
    await box.close()
    world.backend.accounts = [me]
    let sender = try OutboxSender(account: me, backend: world.backend)
    let sync = try #require(world.backend.lastSync)
    await sync.setMessageStore(world.store)
    await sync.setMessageRelays(of: alice, [World.reads])
    await sender.run()
    let wrap = try #require(try world.store.outbox(account: me).first?.event)
    #expect(try await GiftWrap.open(wrap, by: world.alice).text == "on the way")
    await eventually { !world.signer.hasConnections }
  }
}
