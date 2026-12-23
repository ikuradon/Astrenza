import Compose
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

private let alice = TestSigner(label: "messages-alice")
private let bob = TestSigner(label: "messages-bob")
private let carol = TestSigner(label: "messages-carol")
private let now: Int64 = 1_700_000_000

private func wrapped(_ message: DirectMessage, for person: PublicKey, sealedBy signer: TestSigner) async throws -> Event
{
  let seal = try await signer.sign(GiftWrap.seal(message, for: person, by: signer, now: now))
  return try GiftWrap.wrap(seal, for: person, now: now)
}

/// A key store that cannot be asked, as the Keychain of a locked device.
private struct LockedCipher: MessageCipher {
  struct Locked: Error {}
  let publicKey: PublicKey
  func encrypt(_ text: String, to person: PublicKey) async throws -> String { throw Locked() }
  func decrypt(_ payload: String, from person: PublicKey) async throws -> String { throw Locked() }
}

struct GiftWrapTests {
  private func message(
    _ text: String = "hello", from writer: TestSigner = alice, to people: [TestSigner] = [bob]
  ) throws -> DirectMessage {
    try DirectMessage(
      text, to: Conversation(people.map(\.publicKey), without: writer.publicKey), by: writer.publicKey, createdAt: now)
  }

  @Test func everybodyInAConversationOpensTheSameMessageAndARelaySeesNothingOfIt() async throws {
    let sent = try message("hello \"both\"\n例え", to: [bob, carol])
    for person in [alice, bob, carol] {
      let wrap = try await wrapped(sent, for: person.publicKey, sealedBy: alice)
      let opened = try await GiftWrap.open(wrap, by: person)
      #expect(opened.id == sent.id && opened.text == sent.text && opened.author == alice.publicKey)
      let others = [alice, bob, carol].map(\.publicKey).filter { $0 != person.publicKey }.sorted()
      #expect(opened.conversation.people == others)
      #expect(wrap.verify().isValid && wrap.kind == 1059 && wrap.tags == [["p", person.publicKey.hex]])
      #expect(wrap.pubkey != alice.publicKey && (now - 172_800...now).contains(wrap.createdAt))
    }
    let wraps = [
      try await wrapped(sent, for: bob.publicKey, sealedBy: alice),
      try await wrapped(sent, for: bob.publicKey, sealedBy: alice),
    ]
    #expect(wraps[0].pubkey != wraps[1].pubkey, "a key used twice ties the messages together")
    let seal = try await GiftWrap.seal(sent, for: bob.publicKey, by: alice, now: now)
    #expect(seal.kind == 13 && seal.tags.isEmpty && (now - 172_800...now).contains(seal.createdAt))
  }

  /// Anybody can write any name into a message: only the seal's signature counts.
  @Test func aMessageUnderAnotherNameIsRefused() async throws {
    let forged = try await wrapped(try message(), for: bob.publicKey, sealedBy: carol)
    await #expect(throws: MessageProblem.wrongSender) { try await GiftWrap.open(forged, by: bob) }

    // A seal that says it is Alice's, signed by somebody else.
    let real = try await alice.sign(GiftWrap.seal(try message(), for: bob.publicKey, by: alice, now: now))
    let unsigned = Event(
      id: real.id, pubkey: real.pubkey, createdAt: real.createdAt, kind: real.kind, tags: real.tags,
      content: real.content, sig: carol.signature(of: real.id))
    let wrap = try GiftWrap.wrap(unsigned, for: bob.publicKey, now: now)
    await #expect(throws: MessageProblem.wrongSender) { try await GiftWrap.open(wrap, by: bob) }
  }

  @Test func aMessageForOtherPeopleIsNoneForTheAccount() async throws {
    let forBob = try await wrapped(try message(), for: bob.publicKey, sealedBy: alice)
    await #expect(throws: MessageProblem.unreadable) { try await GiftWrap.open(forBob, by: carol) }
    // Alice hands Carol what she wrote to Bob: it is not Carol's conversation.
    let passedOn = try await wrapped(try message(), for: carol.publicKey, sealedBy: alice)
    await #expect(throws: MessageProblem.foreign) { try await GiftWrap.open(passedOn, by: carol) }
  }

  @Test func aDamagedWrapIsUnreadableAndALockedKeySaysNothingAboutIt() async throws {
    let wrap = try await wrapped(try message(), for: bob.publicKey, sealedBy: alice)
    func holding(_ content: String) -> Event {
      alice.sign(createdAt: now, kind: 1059, tags: wrap.tags, content: content)
    }
    var bytes = try #require(Data(base64Encoded: wrap.content))
    bytes[60] ^= 1
    let otherContents = [bytes.base64EncodedString(), "", "?iv=", String(wrap.content.dropLast(4))]
    for content in otherContents {
      await #expect(throws: MessageProblem.unreadable) { try await GiftWrap.open(holding(content), by: bob) }
    }
    let noEvent = holding(try await alice.encrypt("no event", to: bob.publicKey))
    await #expect(throws: MessageProblem.unreadable) { try await GiftWrap.open(noEvent, by: bob) }
    await #expect(throws: LockedCipher.Locked.self) {
      try await GiftWrap.open(wrap, by: LockedCipher(publicKey: bob.publicKey))
    }
  }

  /// A file, and an old message, which has no place in a wrap: its writer never signed it as one.
  @Test(arguments: [15, 4, 1]) func onlyTextMessagesComeOutOfAWrap(kind: Int) async throws {
    let other = UnsignedEvent(
      pubkey: alice.publicKey, createdAt: now, kind: kind, tags: [["p", bob.publicKey.hex]], content: "x")
    let content = try await alice.encrypt(other.json(id: try message().id), to: bob.publicKey)
    let seal = alice.sign(createdAt: now, kind: 13, content: content)
    let wrap = try GiftWrap.wrap(seal, for: bob.publicKey, now: now)
    await #expect(throws: MessageProblem.unknownKind) { try await GiftWrap.open(wrap, by: bob) }
  }

  /// NIP-04, as an older app wrote it: the same conversation as with the new kind, read by both.
  @Test func anOldMessageBelongsToTheConversationWithItsWriter() async throws {
    let old = try alice.oldMessage("old hello", to: bob.publicKey, createdAt: now)
    let received = try await GiftWrap.open(old, by: bob)
    #expect(received.text == "old hello" && received.isOld && received.author == alice.publicKey)
    #expect(received.conversation == Conversation([alice.publicKey], without: bob.publicKey))
    #expect(try await GiftWrap.open(old, by: alice).conversation == message().conversation)
    await #expect(throws: MessageProblem.foreign) { try await GiftWrap.open(old, by: carol) }
  }
}

struct DirectMessageTests {
  private let toBob = Conversation([bob.publicKey], without: alice.publicKey)

  private func refusal(_ text: String) -> ComposeRefusal? {
    do {
      _ = try DirectMessage(text, to: toBob, by: alice.publicKey, createdAt: now)
      return nil
    } catch { return error }
  }

  @Test func aPrivateKeyABlankTextAndOneTooLongForTheRelaysAreNotSent() {
    #expect(refusal("my key: nsec1" + String(repeating: "q", count: 58)) == .containsPrivateKey)
    #expect(refusal(" \n") == .empty)
    #expect(refusal(String(repeating: "a", count: 28_672)) == .tooLong)
    #expect(refusal(String(repeating: "a", count: 28_000)) == nil)
  }

  /// The longest message still fits, wrapped, into the 64 KiB many relays take.
  @Test func theLongestMessageFitsIntoARelaysEvent() async throws {
    let overhead = try DirectMessage("a", to: toBob, by: alice.publicKey, createdAt: now).json.utf8.count - 1
    let text = String(repeating: "a", count: DirectMessage.byteLimit - overhead)
    let message = try DirectMessage(text, to: toBob, by: alice.publicKey, createdAt: now)
    let wrap = try await wrapped(message, for: bob.publicKey, sealedBy: alice)
    #expect(wrap.rawJSON.count < 65_536)
    #expect(try await GiftWrap.open(wrap, by: bob).text == text)
  }

  /// One message of a stranger could otherwise fill a screen with names, or draw answers to thousands.
  @Test func aMessageToACrowdIsLeftOut() {
    func message(to count: Int) -> UnsignedEvent {
      let people = (0..<count).map { TestSigner(label: "messages-crowd-\($0)").publicKey.hex }
      return UnsignedEvent(
        pubkey: alice.publicKey, createdAt: now, kind: 14, tags: ([bob.publicKey.hex] + people).map { ["p", $0] },
        content: "x")
    }
    #expect(throws: MessageProblem.foreign) { try DirectMessage(message(to: 50), for: bob.publicKey) }
    #expect((try? DirectMessage(message(to: 49), for: bob.publicKey))?.conversation.people.count == 50)
  }

  @Test func whatTheAccountWritesToItselfIsAConversationOfItsOwn() async throws {
    let toMyself = Conversation([], without: alice.publicKey)
    let note = try DirectMessage("note", to: toMyself, by: alice.publicKey, createdAt: now)
    let wrap = try await wrapped(note, for: alice.publicKey, sealedBy: alice)
    #expect(try await GiftWrap.open(wrap, by: alice).conversation == toMyself)
  }
}
