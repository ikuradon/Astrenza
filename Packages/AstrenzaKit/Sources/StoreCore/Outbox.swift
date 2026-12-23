import NostrKit
import RelayCore

/// One relay an event of the outbox goes to, and how far that is.
public struct OutboxRelay: Hashable, Sendable {
  public enum Progress: String, Hashable, Sendable {
    /// Not taken yet: tried from `notBefore` on.
    case waiting
    case taken
    /// The relay refused the event for good.
    case refused
    /// Not taken in the time the event was tried for.
    case givenUp
  }

  public let relay: RelayURL
  public var progress: Progress
  /// Attempts that ended without the relay taking the event.
  public var attempts: Int
  /// No attempt before this time (Unix seconds).
  public var notBefore: Int64
  /// The relay may hold the event: it took it, or it was sent there and no answer came. Deleting such an event needs a
  /// deletion request.
  public var mayHold: Bool
  /// What the relay said last against the event (untrusted text, shortened).
  public var reason: String?

  public init(
    relay: RelayURL, progress: Progress = .waiting, attempts: Int = 0, notBefore: Int64 = 0, mayHold: Bool = false,
    reason: String? = nil
  ) {
    self.relay = relay
    self.progress = progress
    self.attempts = attempts
    self.notBefore = notBefore
    self.mayHold = mayHold
    self.reason = reason
  }
}

/// A signed event of an account on its way to relays (decision 0002, "Outbox").
public struct OutboxEntry: Hashable, Sendable {
  public enum Status: Hashable, Sendable {
    case waiting
    /// A relay took it; others may still be tried.
    case sent
    /// No relay took it and none is tried any more: kept until the user tries again or discards it.
    case failed
  }

  public let event: Event
  /// Whose outbox it is in: its author's, but for a wrapped message, which a key used once signed.
  public let account: PublicKey
  /// When it was written, or tried again by the user (Unix seconds): the time it is tried for counts from here.
  public var createdAt: Int64
  /// In the order they are tried.
  public var relays: [OutboxRelay]
  /// The relays of the people the event is for are among `relays`: false while their relay lists are still to be asked
  /// for.
  public var isPlanned: Bool

  public init(
    event: Event, createdAt: Int64, relays: [OutboxRelay], isPlanned: Bool, account: PublicKey? = nil
  ) {
    self.event = event
    self.account = account ?? event.pubkey
    self.createdAt = createdAt
    self.relays = relays
    self.isPlanned = isPlanned
  }

  public var id: EventID { event.id }

  public var status: Status {
    if relays.contains(where: { $0.progress == .taken }) { return .sent }
    return !isPlanned || relays.contains { $0.progress == .waiting } ? .waiting : .failed
  }
}

/// The events an account wrote that are still on their way. An entry's event is in the event table too, so the
/// timelines read it like any other.
public protocol OutboxStore {
  /// Stores the event as `EventStore.insert` does and its entry with it, and removes the entries of `dropping` (their
  /// events stay), all in one write: a crash leaves all of it or nothing.
  mutating func insert(_ event: VerifiedEvent, outbox entry: OutboxEntry, dropping: [EventID]) throws -> InsertResult
  /// Replaces what is stored of an entry; one that is gone stays gone.
  mutating func saveOutbox(_ entry: OutboxEntry) throws
  /// The entry is done. Its event stays.
  mutating func removeOutbox(_ id: EventID) throws
  /// Takes the events back: their entries and the events themselves, in one write. An id without an entry is left alone.
  mutating func discardOutbox(_ ids: [EventID]) throws
  /// The account's entries, oldest first.
  func outbox(account: PublicKey) throws -> [OutboxEntry]
}

extension InMemoryStore: OutboxStore {
  public mutating func insert(_ event: VerifiedEvent, outbox entry: OutboxEntry, dropping: [EventID]) -> InsertResult {
    for id in dropping { outboxEntries[id] = nil }
    outboxEntries[entry.id] = entry
    return insert([event], from: nil)
  }

  public mutating func saveOutbox(_ entry: OutboxEntry) {
    if outboxEntries[entry.id] != nil { outboxEntries[entry.id] = entry }
  }

  public mutating func removeOutbox(_ id: EventID) {
    outboxEntries[id] = nil
  }

  public mutating func discardOutbox(_ ids: [EventID]) {
    for id in ids where outboxEntries.removeValue(forKey: id) != nil { remove(id) }
  }

  public func outbox(account: PublicKey) -> [OutboxEntry] {
    outboxEntries.values.filter { $0.account == account }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
  }
}
