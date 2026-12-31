import AccountKeys
import Compose
import DirectMessages
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import Sync
import Testing

@testable import Astrenza

/// What an account wrote is sent while another one is shown.
@MainActor @Suite(.hangCap)
struct OutboxSenderTests {
  let alice = TestSigner(label: "sender-alice")
  let bob = TestSigner(label: "sender-bob")

  /// Two accounts, one relay each, and a post of both waiting: Bob's sender signs in at Bob's relay with Bob's key,
  /// sends his post and ends. It never comes near Alice's relay.
  @Test func itSendsItsAccountsPostsWithItsOwnKeyAndRelays() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (home, other) = (RelayURL("wss://alice.example.com"), RelayURL("wss://bob.example.com"))
    let network = AnsweringRelays([home, other])
    let backend = LiveAccountBackend(
      defaults: try #require(UserDefaults(suiteName: files.suite)), directory: files.directory,
      caches: files.caches, keys: InMemoryAccountKeyStore(), environment: network.environment, paths: FakePaths())
    let now = Int64(Date.now.timeIntervalSince1970)
    for (signer, relay) in [(alice, home), (bob, other)] {
      backend.currentAccount = signer.publicKey
      try backend.keys.save(signer.accountKey, for: signer.publicKey)
      let store = try backend.store(for: signer.publicKey)
      let list = signer.sign(createdAt: now - 100, kind: 10_002, tags: [["r", relay.string]], content: "")
      _ = try store.insert([try #require(VerifiedEvent(verifying: list))], from: nil)
      let post = signer.sign(createdAt: now, kind: 1, content: "written on the way")
      let entry = OutboxEntry(event: post, createdAt: now, relays: [OutboxRelay(relay: relay)], isPlanned: true)
      _ = try store.insert(try #require(VerifiedEvent(verifying: post)), outbox: entry, dropping: [])
    }
    try #require(await backend.entry(for: bob.publicKey).waiting == 1)

    try await OutboxSender(account: bob.publicKey, backend: backend).run()
    #expect(network.opened == [other])
    #expect(network.relay(other)?.events.map(\.pubkey) == [bob.publicKey])
    #expect(network.relay(other)?.authEventsReceived.map(\.pubkey) == [bob.publicKey])
    #expect(await backend.entry(for: bob.publicKey).waiting == 0)
    #expect(await backend.entry(for: alice.publicKey).waiting == 1)
  }

  /// A message written right before the switch is not sealed yet. The sender does that too: the person's relay gets the
  /// message, and then the account's own one the copy for its other devices.
  @Test func itSealsAndSendsTheMessagesLeft() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (theirs, own) = (RelayURL("wss://alice.example.com"), RelayURL("wss://bob.example.com"))
    // Nobody can be asked here whether to sign in at another one's relay.
    let network = AnsweringRelays([theirs, own], open: [theirs])
    let backend = LiveAccountBackend(
      defaults: try #require(UserDefaults(suiteName: files.suite)), directory: files.directory,
      caches: files.caches, keys: InMemoryAccountKeyStore(), vaults: InMemoryVaultStore(),
      environment: network.environment, paths: FakePaths())
    backend.currentAccount = bob.publicKey
    try backend.keys.save(bob.accountKey, for: bob.publicKey)
    let now = Int64(Date.now.timeIntervalSince1970)
    let lists = [
      bob.sign(createdAt: now - 100, kind: 10_002, tags: [["r", own.string]], content: ""),
      alice.sign(createdAt: now - 100, kind: 10_050, tags: [["relay", theirs.string]], content: ""),
    ]
    _ = try backend.store(for: bob.publicKey)
      .insert(lists.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
    let box = try backend.messageBox(for: bob.publicKey)
    try await box.load()
    try await box.write("written on the way", to: Conversation([alice.publicKey], without: bob.publicKey))
    await box.close()

    try await OutboxSender(account: bob.publicKey, backend: backend).run()
    let message = try #require(network.relay(theirs)?.events.first)
    #expect(try await GiftWrap.open(message, by: alice).text == "written on the way")
    let copy = try #require(network.relay(own)?.events.first)
    #expect(try await GiftWrap.open(copy, by: bob).text == "written on the way")
    #expect(await backend.entry(for: bob.publicKey).messages == 0)
  }

  /// The signer comes before anything is sent, and the link's changes reach the sync as they do for the account shown.
  @Test func itFollowsTheLinkAndStopsWhenAsked() async throws {
    let backend = FakeBackend()
    backend.holdOutboxes = true
    backend.accounts = [alice.publicKey, bob.publicKey]
    for signer in [alice, bob] { try backend.keys.save(signer.accountKey, for: signer.publicKey) }
    let sender = try OutboxSender(account: bob.publicKey, backend: backend)
    let sync = try #require(backend.lastSync)
    #expect(backend.syncAccounts == [bob.publicKey])
    let running = Task { await sender.run() }
    await eventually { await sync.count("sendOutbox") == 1 }
    #expect(await sync.signingAccount == bob.publicKey)
    #expect(await sync.count("followLifecycle") == 1)
    backend.send(.cellular)
    await eventually { await sync.linkCalls == ["mobile data true", "path up"] }
    await sender.stop()
    #expect(await sync.count("stop") == 1)
    await running.value
    #expect(await sync.calls.filter { ["discover", "launch", "startHome"].contains($0) }.isEmpty)
  }

  /// The Keychain cannot be asked while the device is locked, but it can be by the time a relay wants a signature.
  @Test func aKeyTheLockedDeviceKeptBackIsReadLater() async throws {
    let backend = FakeBackend()
    let keys = LockableKeyStore(locked: true)
    try keys.keep(bob.accountKey)
    backend.keys = keys
    backend.accounts = [bob.publicKey]
    let sender = try OutboxSender(account: bob.publicKey, backend: backend)
    await sender.run()
    let signer = try #require(await backend.lastSync?.signer)
    let draft = EventDraft(kind: 22_242, content: "", tags: [], createdAt: 1_700_000_000)
    await #expect(throws: AccountKeyError.self) { try await signer.sign(draft) }
    keys.unlock()
    #expect(try await signer.sign(draft).pubkey == bob.publicKey)
  }
}
