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
  /// It took the event before it was sent it again (`OutboxEntry.add`): a refusal now does not say that it is gone there.
  public var tookOnce: Bool
  /// What the relay said last against the event (untrusted text, shortened).
  public var reason: String?

  public init(
    relay: RelayURL, progress: Progress = .waiting, attempts: Int = 0, notBefore: Int64 = 0, mayHold: Bool = false,
    tookOnce: Bool = false, reason: String? = nil
  ) {
    self.relay = relay
    self.progress = progress
    self.attempts = attempts
    self.notBefore = notBefore
    self.mayHold = mayHold
    self.tookOnce = tookOnce
    self.reason = reason
  }

  /// To be tried from the start, with what is known of the relay.
  public var startedOver: OutboxRelay {
    OutboxRelay(relay: relay, mayHold: mayHold, tookOnce: tookOnce || progress == .taken, reason: reason)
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
  /// The event is out already, whoever wrote it, and goes to further relays: nothing is lost when none of them takes it.
  public let isBroadcast: Bool

  public init(
    event: Event, createdAt: Int64, relays: [OutboxRelay], isPlanned: Bool, account: PublicKey? = nil,
    isBroadcast: Bool = false
  ) {
    self.event = event
    self.account = account ?? event.pubkey
    self.createdAt = createdAt
    self.relays = relays
    self.isPlanned = isPlanned
    self.isBroadcast = isBroadcast
  }

  public var id: EventID { event.id }

  public var status: Status {
    if relays.contains(where: { $0.progress == .taken }) { return .sent }
    return !isPlanned || relays.contains { $0.progress == .waiting } ? .waiting : .failed
  }

  /// Nothing more is done for it. One the account wrote and no relay took is not done, but the user's to decide on.
  public var isDone: Bool {
    isPlanned && (status == .sent || isBroadcast) && !relays.contains { $0.progress == .waiting }
  }

  /// It is on its way as somebody would say it: a relay was not tried yet, or nobody has it. A relay that is tried again
  /// for days does not count.
  public var isUnderWay: Bool {
    !isPlanned || relays.contains { $0.progress == .waiting && $0.attempts == 0 } || status == .waiting && !isBroadcast
  }

  /// It goes to these relays as well, from `time` on. One it has starts over, also one that took it: whoever asks for
  /// that knows that the relay lost it.
  public mutating func add(_ more: [RelayURL], at time: Int64) {
    createdAt = time
    for relay in more {
      guard let index = relays.firstIndex(where: { $0.relay == relay }) else {
        relays.append(OutboxRelay(relay: relay))
        continue
      }
      relays[index] = relays[index].startedOver
    }
  }
}

/// What came of an event the outbox is done with: the relays it went to, each with its end.
public struct Delivery: Hashable, Sendable {
  /// How many are kept for an account, the newest.
  public static let limit = 500

  public let id: EventID
  public var relays: [OutboxRelay]
  /// Unix seconds.
  public let endedAt: Int64

  public init(id: EventID, relays: [OutboxRelay], endedAt: Int64) {
    self.id = id
    self.relays = relays
    self.endedAt = endedAt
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
  /// The account's entries, oldest first, and those of one second in the order they were stored.
  func outbox(account: PublicKey) throws -> [OutboxEntry]
  /// Keeps what came of an event instead of its entry, if it still has one, and instead of what came of it before, in
  /// one write. Beyond `Delivery.limit` the account's oldest go.
  mutating func keep(_ delivery: Delivery, account: PublicKey) throws
  /// What is kept, the newest first.
  func deliveries(account: PublicKey) throws -> [Delivery]
}

extension InMemoryStore: OutboxStore {
  public mutating func insert(_ event: VerifiedEvent, outbox entry: OutboxEntry, dropping: [EventID]) -> InsertResult {
    for id in dropping { outboxEntries[id] = nil }
    outboxEntries[entry.id] = entry
    outboxOrder = outboxOrder.filter { outboxEntries[$0] != nil && $0 != entry.id } + [entry.id]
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
    outboxOrder.compactMap { outboxEntries[$0] }.enumerated().filter { $0.element.account == account }
      .sorted { ($0.element.createdAt, $0.offset) < ($1.element.createdAt, $1.offset) }.map(\.element)
  }

  public mutating func keep(_ delivery: Delivery, account: PublicKey) {
    outboxEntries[delivery.id] = nil
    delivered[account, default: [:]][delivery.id] = delivery
    for old in deliveries(account: account).dropFirst(Delivery.limit) { delivered[account]?[old.id] = nil }
  }

  public func deliveries(account: PublicKey) -> [Delivery] {
    (delivered[account] ?? [:]).values.sorted { ($0.endedAt, $1.id) > ($1.endedAt, $0.id) }
  }
}
