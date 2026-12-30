import NostrKit
import RelayCore
import StoreCore

/// Why an event was not taken by `Sync.publish`: nothing was stored or sent.
public enum PublishError: Error, Hashable, Sendable {
  /// The account has no relay list of its own (kind 10002) that names a relay to write to.
  case noWriteRelays
  /// The person a wrapped message is for names no relay for messages.
  case noMessageRelays
  /// Another account wrote it.
  case otherAccount
  /// Its id or signature does not verify.
  case notVerified
  /// The store could not be read or written, with its error.
  case storeFailed(String)
  /// The sync has stopped.
  case stopped
  /// `Sync.broadcast`: the post is not on this device.
  case notHere
  /// A message, or a post of somebody else's that only they may hand to a relay (`Broadcast.allows`).
  case notForBroadcast
  /// `Sync.broadcast`: its author deleted the post.
  case deleted
  /// `Sync.broadcast`: the post is past the end its author gave it (NIP-40).
  case ended
  /// None of the relays can be sent anything.
  case noRelay
}

/// What the app shows of an event that is still on its way.
public struct OutboxItem: Hashable, Sendable {
  public let kind: Int
  public let createdAt: Int64
  public let status: OutboxEntry.Status
  /// What a relay last said against it, and that relay (the first of the event's relays that said something). The text
  /// is the relay's own or the app's: `UnsentReason` tells which.
  public let relay: RelayURL?
  public let reason: String?
  /// A relay may hold it, although none said so: only a deletion request takes it back.
  public let mayBeHeld: Bool
  /// Each of its relays, and how far that is.
  public let relays: [OutboxRelay]
  /// It was out before, and goes to further relays (`Sync.broadcast`).
  public let isBroadcast: Bool
  /// It is being sent now (`OutboxEntry.isUnderWay`).
  public let isUnderWay: Bool

  public init(_ entry: OutboxEntry) {
    relays = entry.relays
    isBroadcast = entry.isBroadcast
    isUnderWay = entry.isUnderWay
    kind = entry.event.kind
    createdAt = entry.event.createdAt
    status = entry.status
    mayBeHeld = entry.relays.contains(where: \.mayHold)
    let refusal = entry.relays.first { $0.reason != nil }
    relay = refusal?.relay
    reason = refusal?.reason
  }
}
