import Compose
import DirectMessages
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import SignerCore
import Store
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The messages of an account that can write, on the session's fake sync and its relays (`FakeSync.InboxRelay`), at a
/// time the test sets.
@MainActor
final class MessagesHarness {
  static let day: Int64 = 86_400
  static let now: Int64 = 1_800_000_000
  /// Where the account takes messages, reads and writes.
  static let inbox = RelayURL("wss://messages.example.com")
  static let reads = RelayURL("wss://read.example.com")
  static let writes = RelayURL("wss://write.example.com")

  let me = TestSigner(label: "messages-model-me")
  let alice = TestSigner(label: "messages-model-alice")
  let bob = TestSigner(label: "messages-model-bob")
  let backend = FakeBackend()
  let store: GRDBStore
  let session: AccountSession
  let model: MessagesModel
  private let clock = Clock()

  @MainActor
  private final class Clock {
    var now = MessagesHarness.now
  }

  var signer: FixtureSigner { backend.remoteSigner }

  /// `namesInbox`: the account's kind 10050 is on this device. `hasSigner`: its key is with a remote signer instead.
  /// `hasKey`: false for an account that only reads. `waitsForAll`: once a relay answered the others are waited for.
  init(namesInbox: Bool = true, hasSigner: Bool = false, hasKey: Bool = true, waitsForAll: Bool = false) throws {
    store = try GRDBStore()
    backend.timelineStore = store
    backend.messageStore = store
    if !waitsForAll { backend.waitsForNoOtherRelay() }
    if hasSigner {
      backend.remoteSigner.signs(with: me.accountKey)
      let connection = SignerConnection(
        clientKey: TestSigner(label: "messages-model-client").accountKey, signer: FixtureSigner.own.publicKey,
        relays: [RelayURL("wss://relay.example.com/signer")])
      try backend.connections.save(connection, for: me.publicKey)
    } else if hasKey {
      try backend.keys.save(me.accountKey, for: me.publicKey)
    }
    session = try AccountSession(account: me.publicKey, backend: backend)
    model = MessagesModel(session: session, clock: { [clock] in clock.now })
    if namesInbox { try keep([list(of: me, Self.inbox)]) }
  }

  func pass(_ seconds: Int64) {
    clock.now += seconds
    backend.messageClock.time.withLock { $0 = clock.now }
  }

  func keep(_ events: [Event]) throws {
    _ = try store.insert(events.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
  }

  /// Where a person takes messages.
  func list(of person: TestSigner, _ relays: RelayURL...) -> Event {
    person.sign(createdAt: Self.now - 1_000, kind: 10_050, tags: relays.map { ["relay", $0.string] }, content: "")
  }

  /// A message as it reaches the account; `sent`: how long ago, `dated`: how long ago its wrap says, `others`: who else it
  /// is for.
  func wrap(
    _ text: String, from writer: TestSigner, to others: [TestSigner] = [], sent: Int64, dated: Int64? = nil
  ) async throws -> Event {
    let receiver = writer.publicKey == me.publicKey ? alice : me
    let people = Conversation([receiver.publicKey] + others.map(\.publicKey), without: writer.publicKey)
    let message = try DirectMessage(text, to: people, by: writer.publicKey, createdAt: Self.now - sent)
    return try await wrap(message.json, by: writer, dated: dated ?? sent)
  }

  /// Somebody takes a message of theirs back.
  func takingBack(_ message: EventID, by writer: TestSigner) async throws -> Event {
    let deletion = UnsignedEvent(
      pubkey: writer.publicKey, createdAt: Self.now, kind: 5, tags: [["e", message.hex]], content: "")
    return try await wrap(deletion.json(id: message), by: writer, dated: 0)
  }

  private func wrap(_ event: String, by writer: TestSigner, dated: Int64) async throws -> Event {
    let seal = writer.sign(
      createdAt: Self.now, kind: GiftWrap.sealKind, content: try await writer.encrypt(event, to: me.publicKey))
    // `GiftWrap.wrap` picks a date of its own.
    let key = SecretKey.oneTime()
    return try key.sign(
      EventDraft(
        kind: GiftWrap.kind, content: try key.encryptNIP44(seal.rawJSONString, to: me.publicKey),
        tags: [["p", me.publicKey.hex]], createdAt: Self.now - dated))
  }

  /// A session whose relays are known.
  func launch(mobileData: Bool = false) async throws -> FakeSync {
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setMessageStore(store)
    await sync.setWriteRelays([Self.writes])
    var found = DiscoveryResult(account: me.publicKey)
    found.ownReadRelays = [Self.reads]
    let summary = AccountSummary(found)
    await sync.publish {
      $0.discovery.phase = .finished
      $0.discovery.account = summary
      $0.mobileData = mobileData
    }
    return sync
  }

  /// Runs the model until the look of its launch ended and what it brought is opened.
  func running(_ sync: FakeSync) async -> Task<Void, Never> {
    let task = Task { await model.run() }
    await eventually { [self] in model.isLoaded && model.looking == nil && model.owed == nil }
    await model.openedAll()
    return task
  }

  static func holds(_ events: [Event], _ sync: FakeSync, on relay: RelayURL) async {
    await sync.setInbox(relay) { $0.posts = events }
  }

  var texts: [String] { model.conversations.map(\.last.text) }
}
