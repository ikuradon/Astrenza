import AccountKeys
import Compose
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Store
import StoreCore
import Synchronization
import Testing

@testable import DirectMessages

/// An account's box over a store in memory, or in a file, at a time the test sets.
struct BoxBed {
  static let me = TestSigner(label: "box-me")
  static let alice = TestSigner(label: "box-alice")
  static let bob = TestSigner(label: "box-bob")
  static let start: Int64 = 1_700_000_000

  final class Clock: Sendable {
    let time = Mutex(BoxBed.start)
    func set(_ new: Int64) { time.withLock { $0 = new } }
    var now: Int64 { time.withLock { $0 } }
  }

  let store: GRDBStore
  let vaults: InMemoryVaultStore
  let clock: Clock
  let box: MessageBox

  init(store: GRDBStore? = nil, vaults: InMemoryVaultStore = InMemoryVaultStore(), clock: Clock = Clock()) async throws
  {
    self.store = try store ?? GRDBStore()
    self.vaults = vaults
    self.clock = clock
    box = MessageBox(
      account: Self.me.publicKey, store: self.store, vault: vaults.vault(for: Self.me.publicKey), now: { clock.now })
    try await box.load()
  }

  /// The next launch, on the same store.
  func relaunched(vaults other: InMemoryVaultStore? = nil) async throws -> BoxBed {
    try await BoxBed(store: store, vaults: other ?? vaults, clock: clock)
  }

  static func conversation(_ people: TestSigner...) -> Conversation {
    Conversation(people.map(\.publicKey), without: me.publicKey)
  }

  static func message(
    _ text: String, from writer: TestSigner = alice, to people: [TestSigner] = [me], at time: Int64
  ) throws -> DirectMessage {
    try DirectMessage(
      text, to: Conversation(people.map(\.publicKey), without: writer.publicKey), by: writer.publicKey, createdAt: time)
  }

  /// The message as it reaches the account, sealed by its writer or by somebody who pretends to be them.
  static func wrap(_ message: DirectMessage, sealedBy signer: TestSigner? = nil, at time: Int64) async throws -> Event {
    let writer = try #require(signer ?? [me, alice, bob].first { $0.publicKey == message.author })
    let seal = try await writer.sign(GiftWrap.seal(message, for: me.publicKey, by: writer, now: time))
    return try GiftWrap.wrap(seal, for: me.publicKey, now: time)
  }

  /// `writer` takes messages back, as another app does it.
  static func takingBack(_ messages: [EventID], by writer: TestSigner = alice, at time: Int64) async throws -> Event {
    let deletion = UnsignedEvent(
      pubkey: writer.publicKey, createdAt: time, kind: 5, tags: messages.map { ["e", $0.hex] } + [["k", "14"]],
      content: "")
    let seal = writer.sign(
      createdAt: time, kind: GiftWrap.sealKind,
      content: try await writer.encrypt(deletion.json(id: messages[0]), to: me.publicKey))
    return try GiftWrap.wrap(seal, for: me.publicKey, now: time)
  }

  @discardableResult
  func receive(
    _ text: String, from writer: TestSigner = alice, to people: [TestSigner] = [me], at time: Int64
  ) async throws -> Event {
    let wrap = try await Self.wrap(try Self.message(text, from: writer, to: people, at: time), at: time)
    try insert([wrap])
    return wrap
  }

  func insert(_ events: [Event]) throws {
    _ = try store.insert(events.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
  }

  func openAll() async throws {
    while try await box.openNext(by: Self.me) > 0 {}
  }

  func texts(_ conversation: Conversation) async throws -> [String] {
    try await box.messages(of: conversation, newest: 100, without: []).messages.map(\.text)
  }
}
