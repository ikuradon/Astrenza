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
}

/// What the app shows of an event that is still on its way.
public struct OutboxItem: Hashable, Sendable {
  public let kind: Int
  public let createdAt: Int64
  public let status: OutboxEntry.Status
  /// What a relay last said against it, and that relay (the first of the event's relays that said something). The text
  /// is the relay's own.
  public let relay: RelayURL?
  public let reason: String?
  /// A relay may hold it, although none said so: only a deletion request takes it back.
  public let mayBeHeld: Bool

  public init(_ entry: OutboxEntry) {
    kind = entry.event.kind
    createdAt = entry.event.createdAt
    status = entry.status
    mayBeHeld = entry.relays.contains(where: \.mayHold)
    let refusal = entry.relays.first { $0.reason != nil }
    relay = refusal?.relay
    reason = refusal?.reason
  }
}
