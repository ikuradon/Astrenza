import ContentParser
import NostrCrypto
import NostrKit

/// A conversation is told by the people in it (NIP-17): everybody a message names, its writer among them. With one
/// person more or less it is another conversation.
public struct Conversation: Hashable, Sendable {
  /// More than these and the message is left out: each answer is encrypted and sent for everybody on their own, and one
  /// message of a stranger could name thousands.
  public static let peopleLimit = 50

  /// Everybody but the account, sorted. Empty: what the account wrote to itself.
  public let people: [PublicKey]

  public init(_ people: some Sequence<PublicKey>, without account: PublicKey) {
    self.people = Set(people).subtracting([account]).sorted()
  }

  public var isGroup: Bool { people.count > 1 }
}

/// Why an event gives no message. It says nothing of who wrote it or what is in it, so it can be counted and shown.
public enum MessageProblem: Error, Hashable, CaseIterable, Sendable {
  /// It does not decrypt with the account's key, or what comes out is no event: damaged, or meant for another key.
  case unreadable
  /// The message inside names another writer than the one who sealed it, or the seal's signature is wrong.
  case wrongSender
  /// The message is not between the account and the people it names, or it names more than `Conversation.peopleLimit`.
  case foreign
  /// Something else than a text: a file, a reaction.
  case unknownKind
}

/// One message as it is shown: a kind 14, or a kind 4 of older apps with its text decrypted.
public struct DirectMessage: Hashable, Sendable, Identifiable {
  public static let kind = 14
  /// NIP-04: everybody sees who wrote to whom and when. The app reads it and never writes it.
  public static let oldKind = 4

  /// The bytes of a message's JSON at most. Encrypted twice it grows to 55 kB, and many relays take no event over 64.
  public static let byteLimit = 28_672

  /// The message itself, nobody's signature on it.
  public let event: UnsignedEvent
  /// From the fields: what a message says its id is could be another message's, which would then be hidden.
  public let id: EventID
  public let conversation: Conversation

  public var author: PublicKey { event.pubkey }
  public var text: String { event.content }
  public var isOld: Bool { event.kind == Self.oldKind }
  /// The name it gives its conversation (NIP-17), on one line; empty: it takes the name away. Nil: it says nothing of it,
  /// as most do.
  public var subject: String? {
    isOld ? nil : event.tags(named: "subject").first.map { Self.line($0.value ?? "", 100) }
  }

  /// The message `event` is for `account`. Hand it only what `open` returned or the account wrote.
  public init(_ event: UnsignedEvent, for account: PublicKey) throws(MessageProblem) {
    guard event.kind == Self.kind || event.kind == Self.oldKind else { throw .unknownKind }
    let named = event.tags(named: "p").compactMap { $0.value.flatMap(PublicKey.init(hex:)) }
    let everybody = Set(named).union([event.pubkey])
    // A message that names nobody has no conversation, and one that does not name the account belongs to other people:
    // among them it would look as if they had written to the account.
    guard !named.isEmpty, everybody.contains(account), everybody.count <= Conversation.peopleLimit + 1 else {
      throw .foreign
    }
    self.event = event
    conversation = Conversation(everybody, without: account)
    id = EventVerifier.id(
      pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags, content: event.content)
  }

  /// A new message to everybody in the conversation. It is posted as written; one that holds a private key is refused
  /// like a post.
  public init(
    _ text: String, to conversation: Conversation, by account: PublicKey, createdAt: Int64
  ) throws(ComposeRefusal) {
    guard !text.allSatisfy(\.isWhitespace) else { throw .empty }
    guard !DraftTags.containsPrivateKey(text) else { throw .containsPrivateKey }
    let people = conversation.people.isEmpty ? [account] : conversation.people
    event = UnsignedEvent(
      pubkey: account, createdAt: createdAt, kind: Self.kind, tags: people.map { ["p", $0.hex] }, content: text)
    id = EventVerifier.id(
      pubkey: account, createdAt: createdAt, kind: Self.kind, tags: event.tags, content: text)
    self.conversation = conversation
    guard json.utf8.count <= Self.byteLimit else { throw .tooLong }
  }

  /// The start of what somebody wrote, on one line: so many characters, and at most eight times as many scalars, since
  /// one letter holds any number of marks.
  public static func line(_ text: String, _ limit: Int) -> String {
    Substring(text.unicodeScalars.prefix(limit * 8)).prefix(limit).split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
  }

  /// The message as it is sealed.
  public var json: String { event.json(id: id) }
}
