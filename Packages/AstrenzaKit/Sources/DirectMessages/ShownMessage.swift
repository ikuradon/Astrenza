import Compose
import NostrKit
import RelayCore

/// A message's place among the others: by time, and by id within a second.
public struct MessagePlace: Hashable, Comparable, Sendable {
  public let time: Int64
  public let id: EventID

  public static func < (lhs: Self, rhs: Self) -> Bool { (lhs.time, lhs.id) < (rhs.time, rhs.id) }
}

/// Why somebody did not get a message.
public enum MessageFailure: Hashable, Sendable {
  /// They name no relay for messages: nobody can write to them.
  case takesNone
  /// Nobody who would know where they take messages answered.
  case noAnswer
  /// The account's key, or what holds it, did not seal it.
  case notSigned
  /// None of their relays took it. What one of them said, or the app of it (`UnsentReason`).
  case refused(RelayURL?, String?)
}

/// Where a message of the account stands.
public enum MessageDelivery: Hashable, Sendable {
  /// A relay of everybody it is for took it. Every message of somebody else says so too.
  case sent
  case waiting
  /// These people did not get it, and will not without another try. `nobodyGotIt`: no one else did either.
  case failed([PublicKey], MessageFailure, nobodyGotIt: Bool)
}

/// A message as a conversation shows it.
public struct ShownMessage: Hashable, Sendable, Identifiable {
  public let author: PublicKey
  public let text: String
  public let place: MessagePlace
  /// Of the old kind (NIP-04): others can see who wrote to whom and when.
  public let isOld: Bool
  public let delivery: MessageDelivery

  public var id: EventID { place.id }
  public var time: Int64 { place.time }
}

/// A conversation as the list shows it.
public struct ConversationSummary: Hashable, Sendable, Identifiable {
  public let conversation: Conversation
  /// The name of a group that has one.
  public let subject: String?
  /// Its newest message, with the text's first words on one line.
  public let last: ShownMessage
  /// Something came that was not on screen yet.
  public let isUnread: Bool
  /// The last of it by each person, the oldest first.
  public let new: [NewMessage]
  /// Who wrote in it, the account too when it did.
  public let writers: Set<PublicKey>
  /// Somebody did not get something the account wrote here.
  public let hasFailed: Bool

  public var id: Conversation { conversation }

  /// Neither the account nor somebody it follows wrote in it. Anybody can write to anybody, and name whom they like as the
  /// others in a group.
  public func isRequest(to account: PublicKey, following follows: Set<PublicKey>) -> Bool {
    !conversation.people.isEmpty && !writers.contains(account) && writers.isDisjoint(with: follows)
  }
}

/// A message that was not on screen yet: nothing of what it says.
public struct NewMessage: Hashable, Sendable {
  /// What it came in, encrypted, as the relays have it.
  public let event: EventID
  public let time: Int64

  /// Nil: it is not there any more.
  init?(by writer: PublicKey, at time: Int64, in entries: [MessageBox.Entry]) {
    let entry = entries.last { $0.place.time == time && $0.author == writer }
    guard case .event(let event) = entry?.source else { return nil }
    (self.event, self.time) = (event, time)
  }
}
