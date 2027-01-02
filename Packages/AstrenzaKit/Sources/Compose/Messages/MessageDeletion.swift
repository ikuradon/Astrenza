import NostrCrypto
import NostrKit

/// The writer of messages takes them back: a deletion (kind 5, NIP-09) that travels like a message, in a seal and a wrap
/// (NIP-17). It names messages by their ids and says nothing of who wrote them, so whoever reads it compares that
/// (`author`): nobody takes back what somebody else wrote.
public struct MessageDeletion: Hashable, Sendable {
  public static let kind = 5
  /// It names more: the others stay. Anybody can send thousands of these, and what they name is held in memory.
  public static let limit = 100

  /// The deletion itself, nobody's signature on it.
  public let event: UnsignedEvent
  public let messages: Set<EventID>

  public var author: PublicKey { event.pubkey }

  /// Hand it only what came out of a seal of its author.
  public init(_ event: UnsignedEvent) throws(MessageProblem) {
    guard event.kind == Self.kind else { throw .unknownKind }
    messages = Set(
      event.tags(named: "e").lazy.compactMap { $0.value.flatMap(EventID.init(hex:)) }.prefix(Self.limit))
    guard !messages.isEmpty else { throw .unknownKind }
    self.event = event
  }

  /// The deletion as it is kept.
  public var json: String {
    event.json(
      id: EventVerifier.id(
        pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags, content: event.content))
  }
}

/// What came out of a wrap, or of an older kind 4.
public enum WrapContent: Hashable, Sendable {
  case message(DirectMessage)
  case deletion(MessageDeletion)

  /// What `event` is for `account`. Hand it only what came out of a seal of its author.
  public init(_ event: UnsignedEvent, for account: PublicKey) throws(MessageProblem) {
    if event.kind == MessageDeletion.kind {
      self = .deletion(try MessageDeletion(event))
    } else {
      self = .message(try DirectMessage(event, for: account))
    }
  }
}
