import AccountKeys
import AlertCore
import Compose
import DirectMessages
import FakeRelay
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import SignerCore
import Store
import StoreCore
import Testing

@testable import Astrenza

/// New posts of chosen people, and direct messages (docs/spec.md, "Notifications").
extension AlertCheckTests {
  private func choose(
    for account: TestSigner, in backend: LiveAccountBackend, _ change: (inout AlertChoices) -> Void
  ) {
    AlertBooks(backend: backend).change(account.publicKey, at: now) { book in
      var choices = book.choices
      change(&choices)
      book.choose(choices, at: now - 3_600)
    }
  }

  /// Alice does not follow Carol, and Carol's list names none of the relays Alice reads on.
  @Test func newPostsAreAlsoLookedForWhereTheirWriterWrites() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let post = carol.sign(createdAt: now - 60, kind: 1, content: "news of mine")
    let answer = carol.sign(createdAt: now - 50, kind: 1, tags: [["e", post.id.hex, "", "root"]], content: "and more")
    let (own, theirs) = (Self.relay("own"), Self.relay("theirs", [post, answer]))
    let network = AnsweringRelays([own, theirs])
    let backend = try backend(files, network)
    try add(alice, reading: [own], to: backend)
    let list = carol.sign(
      createdAt: now - 9_000, kind: 10_002, tags: [["r", theirs.config.url.string, "write"]], content: "")
    _ = try backend.store(for: alice.publicKey).insert([try #require(VerifiedEvent(verifying: list))], from: nil)
    choose(for: alice, in: backend) { ($0.kinds, $0.from, $0.people) = ([], .follows, [carol.publicKey]) }
    #expect(await look(backend).map(\.events) == [[post.id]])
    #expect(network.opened == [own.config.url, theirs.config.url])
  }

  // MARK: Messages

  /// A message of `writer` as it reaches Alice, or Alice's own copy of one to Bob, `secondsAgo`.
  private func message(from writer: TestSigner, _ secondsAgo: Int64) async throws -> Event {
    let other = writer.publicKey == alice.publicKey ? bob : alice
    let text = try DirectMessage(
      "a synthetic message", to: Conversation([other.publicKey], without: writer.publicKey), by: writer.publicKey,
      createdAt: now - secondsAgo)
    let seal = try await writer.sign(GiftWrap.seal(text, for: alice.publicKey, by: writer, now: now))
    return try GiftWrap.wrap(seal, for: alice.publicKey, now: now)
  }

  /// Alice follows Bob, mutes Dave, takes messages on `inbox`, and opened hers here an hour ago for the first time.
  private func takesMessages(
    on inbox: FakeRelay, muting muted: TestSigner, in backend: LiveAccountBackend, _ files: LiveAccountBackendTests
  ) async throws {
    let store = try backend.store(for: alice.publicKey)
    let records = [
      alice.sign(createdAt: now - 9_000, kind: 10_050, tags: [["relay", inbox.config.url.string]], content: ""),
      alice.sign(createdAt: now - 9_000, kind: 3, tags: [["p", bob.publicKey.hex]], content: ""),
      alice.sign(createdAt: now - 9_000, kind: 10_000, tags: [["p", muted.publicKey.hex]], content: ""),
    ]
    _ = try store.insert(records.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
    let box = MessageBox(
      account: alice.publicKey, store: store, vault: files.vaults.vault(for: alice.publicKey),
      now: { [now] in now - 3_600 })
    try await box.load()
    await box.close()
    choose(for: alice, in: backend) { $0.kinds.insert(.message) }
  }

  /// The relay shows messages only to their reader. While they cannot be opened nobody is asked, nothing is told and
  /// nothing noted: the account's own copy would ring.
  @Test func onlyAMessageThatCouldBeOpenedIsTold() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let dave = TestSigner(label: "alerts-dave")
    let wanted = try await message(from: bob, 60)
    let others = [
      try await message(from: alice, 90), try await message(from: dave, 50), try await message(from: carol, 40),
    ]
    let own = Self.relay("own")
    let inbox = Self.relay("inbox", [wanted] + others) { $0.authRequiredForReads = true }
    let network = AnsweringRelays([own, inbox])
    let keys = LockableKeyStore(locked: true)
    try keys.keep(alice.accountKey)
    let backend = try backend(files, network, keys: keys)
    try add(alice, reading: [own], to: backend)
    try await takesMessages(on: inbox, muting: dave, in: backend, files)

    #expect(await look(backend).isEmpty)
    #expect(network.opened == [own.config.url])
    keys.unlock()
    let found = await look(backend)
    #expect(found.map(\.events) == [[wanted.id]])
    // Not told: iOS did not take it, so the next look has it again, and none after that.
    #expect(await look(backend).map(\.events) == [[wanted.id]])
    AlertBooks(backend: backend).change(alice.publicKey, at: now) {
      $0.announce([Alert(messageIn: wanted.id, to: alice.publicKey, seenAt: now)], at: now)
    }
    #expect(await look(backend).isEmpty)
  }

  /// It would light up another device for each message.
  @Test func aRemoteSignerIsNotAskedForMessages() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (own, inbox) = (Self.relay("own"), Self.relay("inbox", [try await message(from: bob, 60)]))
    let network = AnsweringRelays([own, inbox])
    let connections = InMemorySignerConnectionStore()
    connections.save(
      SignerConnection(clientKey: .oneTime(), signer: bob.publicKey, relays: [RelayURL("wss" + "://127.0.0.1:4848")]),
      for: alice.publicKey)
    let backend = try backend(files, network, connections: connections)
    try add(alice, reading: [own], to: backend)
    try await takesMessages(on: inbox, muting: carol, in: backend, files)
    #expect(await look(backend).isEmpty)
    #expect(network.opened == [own.config.url])
  }
}
