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

/// Signs events for one account: a key in the Keychain, later a remote signer (NIP-46). It may take as long as a
/// person needs to confirm, or fail.
public protocol EventSigner: Sendable {
  var publicKey: PublicKey { get }
  func sign(_ draft: EventDraft) async throws -> Event
}
