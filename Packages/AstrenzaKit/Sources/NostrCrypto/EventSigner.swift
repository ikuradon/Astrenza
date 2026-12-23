import NostrKit

/// An event before it is signed: everything but the author, the id and the signature.
public struct EventDraft: Hashable, Sendable {
  public var kind: Int
  public var content: String
  public var tags: [Tag]
  /// Unix seconds.
  public var createdAt: Int64

  public init(kind: Int, content: String, tags: [Tag] = [], createdAt: Int64) {
    self.kind = kind
    self.content = content
    self.tags = tags
    self.createdAt = createdAt
  }

  /// The id the event has once `pubkey` signs it (NIP-01).
  public func id(by pubkey: PublicKey) -> EventID {
    EventVerifier.id(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
  }

  /// Whether `event` is exactly this draft, signed by `pubkey` with a signature that verifies: what a signer returned
  /// is checked before anything is stored or sent.
  public func isSigned(as event: Event, by pubkey: PublicKey) -> Bool {
    event.pubkey == pubkey && event.id == id(by: pubkey) && EventVerifier.verify(event).isValid
  }
}

/// Signs events for one account: a key in the Keychain, or a remote signer (NIP-46). It may take as long as a person
/// needs to confirm, or fail.
public protocol EventSigner: Sendable {
  var publicKey: PublicKey { get }
  /// Whether somebody may have to confirm elsewhere first: whoever waits for it says so and stays usable.
  var mayTakeLong: Bool { get }
  func sign(_ draft: EventDraft) async throws -> Event
}

extension EventSigner {
  public var mayTakeLong: Bool { false }
}

/// Reads what one account encrypted to itself, such as the private part of its mute list (NIP-51), wherever its key is.
/// Like signing, it may take as long as a person needs, or fail: with a `DecryptionError` when the text cannot be read,
/// with the key store's or the signer's own error when the key cannot be asked.
public protocol SelfDecrypter: Sendable {
  var publicKey: PublicKey { get }
  /// The text of `payload` (NIP-44, or NIP-04 from older clients). Hand it only the content of an event the account
  /// signed, once that is verified.
  func decryptOwn(_ payload: String) async throws -> String
}

/// Encrypts for one account to another person and reads what that person encrypted to it (NIP-44), for direct messages,
/// wherever the account's key is. Like signing, each call may take seconds, or fail: with a `DecryptionError` when the
/// text cannot be read, with an `EncryptionError` when it cannot be written, and with the key store's or the signer's
/// own error when the key cannot be asked, which says nothing about the text.
public protocol MessageCipher: Sendable {
  var publicKey: PublicKey { get }
  func encrypt(_ text: String, to person: PublicKey) async throws -> String
  /// The text of `payload`: NIP-44, or NIP-04 when it is written as one (`?iv=`).
  func decrypt(_ payload: String, from person: PublicKey) async throws -> String
}

/// Everything an account's key is asked for, each through the protocol that needs it.
public typealias AccountSigner = EventSigner & SelfDecrypter & MessageCipher
