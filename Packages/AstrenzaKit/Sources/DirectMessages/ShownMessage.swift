import Compose
import NostrKit

/// A message's place among the others: by time, and by id within a second.
public struct MessagePlace: Hashable, Comparable, Sendable {
  public let time: Int64
  public let id: EventID

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.time, lhs.id) < (rhs.time, rhs.id) }
}

/// A message as a conversation shows it.
public struct ShownMessage: Hashable, Sendable, Identifiable {
  public let author: PublicKey
  public let text: String
  public let place: MessagePlace
  /// Of the old kind (NIP-04): others can see who wrote to whom and when.
  public let isOld: Bool

  public var id: EventID { place.id }
  public var time: Int64 { place.time }
}

/// A conversation as the list shows it.
public struct ConversationSummary: Hashable, Sendable, Identifiable {
  public let conversation: Conversation
  /// Its newest message, with the text's first words on one line.
  public let last: ShownMessage
  /// Something came that was not on screen yet.
  public let isUnread: Bool
  /// The account wrote in it.
  public let isAnswered: Bool

  public var id: Conversation { conversation }
}
