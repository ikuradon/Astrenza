import NostrCrypto
import NostrKit
import SyncCore

/// How a message travels (NIP-17, NIP-59): encrypted to one person in a seal the writer signs, and the seal encrypted
/// again in a wrap signed by a key made for it alone. A relay sees a stranger's event for that person, and neither who
/// wrote it nor when.
public enum GiftWrap {
  public static let kind = MessageRoutes.wrapKind
  public static let sealKind = 13
  /// How far the times of seal and wrap are set back at most: two days, as NIP-59 has it. Whoever asks a relay for
  /// what is new asks this much further back.
  public static let setBack: Int64 = 172_800

  /// The seal of `message` for one person, for the account to sign: it names nobody and tells no time.
  public static func seal(
    _ message: DirectMessage, for person: PublicKey, by cipher: some MessageCipher, now: Int64
  ) async throws -> EventDraft {
    EventDraft(
      kind: sealKind, content: try await cipher.encrypt(message.json, to: person), createdAt: earlier(than: now))
  }

  /// The signed seal, wrapped for the person it was sealed for.
  public static func wrap(_ seal: Event, for person: PublicKey, now: Int64) throws -> Event {
    let key = SecretKey.oneTime()
    return try key.sign(
      EventDraft(
        kind: kind, content: try key.encryptNIP44(seal.rawJSONString, to: person), tags: [["p", person.hex]],
        createdAt: earlier(than: now)))
  }

  /// The message in a wrap, or in an older kind 4, whose own signature was verified.
  public static func open(_ event: Event, by cipher: some MessageCipher) async throws -> DirectMessage {
    guard case .message(let message) = try await content(of: event, by: cipher) else {
      throw MessageProblem.unknownKind
    }
    return message
  }

  /// What is in a wrap, or in an older kind 4, whose own signature was verified. Throws a `MessageProblem` for one that
  /// holds nothing the app reads, for good; any other error is the key's or the signer's, and the event can be opened
  /// later.
  public static func content(of event: Event, by cipher: some MessageCipher) async throws -> WrapContent {
    if event.kind == DirectMessage.oldKind { return .message(try await openOld(event, by: cipher)) }
    guard event.kind == kind else { throw MessageProblem.unknownKind }
    let sealed = try await text(event.content, from: event.pubkey, by: cipher)
    guard let seal = try? Event(json: sealed), seal.kind == sealKind else { throw MessageProblem.unreadable }
    // Before anything more is decrypted: the seal's signature is the only thing that says who wrote it.
    guard EventVerifier.verify(seal).isValid else { throw MessageProblem.wrongSender }
    let written = try await text(seal.content, from: seal.pubkey, by: cipher)
    guard let message = try? UnsignedEvent(json: written) else { throw MessageProblem.unreadable }
    guard message.pubkey == seal.pubkey else { throw MessageProblem.wrongSender }
    // An old one never travels in a wrap.
    guard message.kind != DirectMessage.oldKind else { throw MessageProblem.unknownKind }
    return try WrapContent(message, for: cipher.publicKey)
  }

  private static func openOld(_ event: Event, by cipher: some MessageCipher) async throws -> DirectMessage {
    let account = cipher.publicKey
    let receiver = event.tags(named: "p").lazy.compactMap { $0.value.flatMap(PublicKey.init(hex:)) }.first
    guard let receiver, event.pubkey == account || receiver == account else { throw MessageProblem.foreign }
    let other = event.pubkey == account ? receiver : event.pubkey
    let text: String
    do { text = try await cipher.decrypt(event.content, from: other) } catch is DecryptionError {
      throw MessageProblem.unreadable
    }
    // Written to one person: further `p` tags are the older apps' own, and would make a group of it.
    return try DirectMessage(
      UnsignedEvent(
        pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: [["p", receiver.hex]],
        content: text),
      for: account)
  }

  private static func text(
    _ payload: String, from person: PublicKey, by cipher: some MessageCipher
  ) async throws -> String {
    // NIP-04 has no MAC and no place here.
    guard !payload.contains("?iv=") else { throw MessageProblem.unreadable }
    do { return try await cipher.decrypt(payload, from: person) } catch is DecryptionError {
      throw MessageProblem.unreadable
    }
  }

  private static func earlier(than now: Int64) -> Int64 { now - Int64.random(in: 0...setBack) }
}
