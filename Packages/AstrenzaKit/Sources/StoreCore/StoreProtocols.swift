import NostrCrypto
import NostrKit
import RelayCore

/// An event whose id and signature verified. There are two ways to get one, and both need a verification: verify it
/// (`init?(verifying:)`), or show the `VerifiedSignature` proof that a verified event handed out for its id
/// (`init?(_:proof:)`). So the store protocols cannot be handed an unverified event.
public struct VerifiedEvent: Hashable, Sendable {
  public let event: Event

  public init?(verifying event: Event) {
    guard EventVerifier.verify(event).isValid else { return nil }
    self.event = event
  }

  /// A copy of an event whose signature was verified before, accepted without a second Schnorr check (decision 0002,
  /// "Transport": verify once). The proof can only come from a `VerifiedEvent` (`signatureProof`), so no code can
  /// reach this initializer for a signature that was not verified.
  ///
  /// Why this is sound: the copy must carry the proof's id and signature, and its fields must hash to its id, under
  /// strict NIP-01 or the `JSON.stringify` form (decision 0003, "Event ids"), as full verification requires. Both
  /// serializations are injective and never produce each other's bytes (strict output has no `\u00XX` escape), so a
  /// copy whose fields recompute to the same id has the same pubkey, created_at, kind, tags and content as the event
  /// that was verified, short of a SHA-256 collision. The signature was verified over that id for that pubkey, so it
  /// verifies for the copy too. The copy itself is used, never a remembered event, and a copy with other fields under
  /// the same id fails the recomputation and is verified in full (and rejected).
  package init?(_ event: Event, proof: VerifiedSignature) {
    guard event.id == proof.id, event.sig == proof.signature,
      EventVerifier.computedID(of: event) == event.id || EventVerifier.jsonStringifyID(of: event) == event.id
    else { return nil }
    self.event = event
  }

  public var id: EventID { event.id }

  /// The proof that this event's signature verified for its id, for `init?(_:proof:)` on a later copy.
  public var signatureProof: VerifiedSignature { VerifiedSignature(id: event.id, signature: event.sig) }
}

/// Proof that a signature verified for an event id. Opaque: its initializer is private to this file and only
/// `VerifiedEvent.signatureProof` calls it, so a proof exists only for a signature that was verified.
public struct VerifiedSignature: Hashable, Sendable {
  public let id: EventID
  public let signature: Signature

  fileprivate init(id: EventID, signature: Signature) {
    self.id = id
    self.signature = signature
  }
}

/// What an insert did with each event.
public struct InsertResult: Hashable, Sendable {
  public var inserted: [EventID] = []
  /// Already stored: only the relay that sent it was recorded.
  public var duplicates: [EventID] = []
  /// A replaceable event older than the stored one of its key (or the same age with a higher id): not stored.
  public var superseded: [EventID] = []
  /// Past the end its writer gave it (NIP-40): not stored.
  public var ended: [EventID] = []

  public init() {}
}

/// Events, shared across accounts (plan 5.3). Calls are synchronous: the world loop writes inline, and the GRDB store
/// (M2b-4) implements the same protocol over its own queue. Every call can throw (a database write or read can fail).
public protocol EventStore {
  /// Inserts verified events idempotently and records which relay sent each one (`event_seen`). Replaceable kinds
  /// (0, 3, 10000-19999) keep only the newest per author and kind, addressable kinds (30000-39999) per author, kind and
  /// `d` tag; on equal `created_at` the lower id wins (NIP-01).
  mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult
  /// Stored events matching the filter, newest first (ties by lower id first, NIP-01), at most `limit`. The GRDB store
  /// leaves out what has ended (`Event.hasEnded(at:)`) here, on a page and in a count, and takes none of it in.
  func events(matching filter: Filter) throws -> [Event]
  /// Also one that has ended.
  func event(id: EventID) throws -> Event?
  /// The relays an event was received from.
  func relays(seen id: EventID) throws -> Set<RelayURL>
  /// The stored events matching the filter, ended ones too, as a comparison with a relay names them (NIP-77).
  func known(matching filter: Filter) throws -> [Negentropy.Item]
  /// Notes of stored events that the relay has them, too, as `insert` does of those it sends again.
  mutating func noteSeen(_ ids: [EventID], on relay: RelayURL) throws
  /// Those of these events that one of `sent.relays` sent, for its search when it has one. Its filter is not looked at.
  func sent(_ ids: [EventID], as sent: SentFilter) throws -> Set<EventID>
  /// What `events(matching:)` lists, read for a timeline: a filter of authors and kinds with a limit, the newest page
  /// of a feed. A store may read it in time order (the GRDB store walks its time index, decision 0002, M2b-6b), which
  /// is fast while the feed's authors write most of the newest events it holds.
  func timelineEvents(matching filter: Filter) throws -> [Event]
  /// One page of a timeline read from a place in the order (keyset paging): the stored events matching the filter
  /// below the cursor (`older`, newest first) or above it (`newer`, oldest first), the cursor's own event too when
  /// `inclusive`, at most `limit` (none when it is not positive). With no cursor, from the newest (`older`) or the
  /// oldest (`newer`) event. The filter's own `limit` is not used. Ties on `created_at` page by id bytes, so a page
  /// that ends inside one second continues from its last event with none lost or repeated. Events deleted by their
  /// author are listed: a reader that moves its cursor by what a page returned moves past them.
  func timelinePage(
    matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event]
  /// The same page of the events alone that one of some relays sent.
  func timelinePage(
    matching sent: SentFilter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event]
  /// How many stored events match the filter strictly inside `range`, leaving out those their own author deleted (an
  /// `e` tag of a stored kind 5 by the same author; a deletion by anyone else keeps them), counted up to `cap` (0 when
  /// it is not positive). With a marker or an unread range, only the events strictly newer than the marker or inside
  /// the unread range count. The filter's own `limit` is not used.
  func timelineCount(
    matching filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?,
    unreadRange: UnreadRange?, cap: Int
  ) throws -> Int
}

extension EventStore {
  public func known(matching filter: Filter) throws -> [Negentropy.Item] {
    try events(matching: filter).map { Negentropy.Item(createdAt: $0.createdAt, id: $0.id) }
  }

  public mutating func noteSeen(_ ids: [EventID], on relay: RelayURL) throws {}

  public func timelineEvents(matching filter: Filter) throws -> [Event] {
    try events(matching: filter)
  }

  /// Over `events(matching:)`, for stores that wrap another one.
  public func timelinePage(
    matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event] {
    try events(near: cursor, matching: filter, direction).timelinePage(
      matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
  }

  // A store that notes no searches holds nothing of one.
  public func sent(_ ids: [EventID], as sent: SentFilter) throws -> Set<EventID> {
    guard sent.search == nil else { return [] }
    return Set(try ids.filter { try !relays(seen: $0).isDisjoint(with: sent.relays) })
  }

  public func timelinePage(
    matching sent: SentFilter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event] {
    let candidates = try events(near: cursor, matching: sent.filter, direction)
    let ids = try self.sent(candidates.map(\.id), as: sent)
    return candidates.filter { ids.contains($0.id) }.timelinePage(
      matching: sent.filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
  }

  private func events(
    near cursor: TimelineCursor?, matching filter: Filter, _ direction: TimelineDirection
  ) throws -> [Event] {
    var candidates = filter
    candidates.limit = nil
    if let cursor {
      switch direction {
      case .older: candidates.until = min(filter.until ?? .max, cursor.createdAt)
      case .newer: candidates.since = max(filter.since ?? .min, cursor.createdAt)
      }
    }
    return try events(matching: candidates)
  }

  /// Over `events(matching:)`, for stores that wrap another one.
  public func timelineCount(
    matching filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?,
    unreadRange: UnreadRange?, cap: Int
  ) throws -> Int {
    guard cap > 0 else { return 0 }
    var candidates = filter
    candidates.limit = nil
    if let upper = range.upper { candidates.until = min(filter.until ?? .max, upper.createdAt) }
    if let lower = range.lower { candidates.since = max(filter.since ?? .min, lower.createdAt) }
    let events = try events(matching: candidates)
    let named = events.map(\.id.hex)
    let deletions = named.isEmpty ? [] : try self.events(matching: Filter(kinds: [5], tagValues: ["e": named]))
    let targets = TimelineReads.deletionTargets(deletions)
    return events.lazy.filter { targets[$0.id]?.contains($0.pubkey) != true }
      .timelineCount(matching: filter, between: range, newerThan: marker, unreadRange: unreadRange, cap: cap)
  }
}

/// Filter shapes and completed intervals per account and relay (decision 0002, "Coverage per author": what one
/// account's REQs proved says nothing about another account's view, which AUTH can change).
public protocol CoverageStore {
  /// Records the shape of a REQ actually sent to a relay for an account.
  mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) throws
  func filterShapes(relay: RelayURL, account: PublicKey) throws -> Set<FilterShape>
  /// Records a completed interval (only after EOSE, from the pager). Overlapping and adjacent intervals merge.
  mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) throws
  /// Completed intervals of an account, relay and shape, merged and sorted.
  func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) throws -> [ClosedRange<Int64>]
  /// Withdraws a claim: cuts `since...until` from every completed interval of the account on the interval's relay
  /// whose shape may hold the same events (`FilterShape.mayShareEvents`). It only ever removes coverage.
  mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) throws
  /// What clean-ups by age took of the account's coverage on the relay; nil: nothing.
  func cutCoverage(relay: RelayURL, account: PublicKey) throws -> CutCoverage?
}

extension CoverageStore {
  // A store that deletes nothing for its age cuts nothing.
  public func cutCoverage(relay: RelayURL, account: PublicKey) throws -> CutCoverage? { nil }
}

/// The coverage of people a clean-up by age cut (docs/spec.md, "Storage"). They were covered before, so what they lack
/// after `through` is a hole, which the coverage that is left cannot tell when nothing of the older one is.
public struct CutCoverage: Hashable, Sendable {
  /// The newest second an event was deleted from.
  public let through: Int64
  /// The shapes that lost something, each with everybody in one of its kinds together.
  public let shapes: Set<FilterShape>

  public init(through: Int64, shapes: Set<FilterShape>) { (self.through, self.shapes) = (through, shapes) }
}

public typealias SyncStore = CoverageStore & EventStore

/// Replaceable-event keys (NIP-01). The `d` identifier compares by its UTF-8 bytes, as relays and `Filter.matches`
/// compare tag values, not by Swift's canonical string equivalence: "café" precomposed and decomposed are two keys.
public enum ReplaceableKey: Hashable, Sendable {
  case replaceable(PublicKey, kind: Int)
  case addressable(PublicKey, kind: Int, identifier: String)

  public init?(_ event: Event) {
    switch event.kind {
    case 0, 3, 10_000..<20_000: self = .replaceable(event.pubkey, kind: event.kind)
    case 30_000..<40_000:
      let identifier = event.tags.first { $0.name == "d" }?.value ?? ""
      self = .addressable(event.pubkey, kind: event.kind, identifier: identifier)
    default: return nil
    }
  }

  public static func == (lhs: ReplaceableKey, rhs: ReplaceableKey) -> Bool {
    switch (lhs, rhs) {
    case (.replaceable(let lhsKey, let lhsKind), .replaceable(let rhsKey, let rhsKind)):
      lhsKey == rhsKey && lhsKind == rhsKind
    case (
      .addressable(let lhsKey, let lhsKind, let lhsIdentifier), .addressable(let rhsKey, let rhsKind, let rhsIdentifier)
    ):
      lhsKey == rhsKey && lhsKind == rhsKind && lhsIdentifier.utf8.elementsEqual(rhsIdentifier.utf8)
    default: false
    }
  }

  public func hash(into hasher: inout Hasher) {
    switch self {
    case .replaceable(let key, let kind):
      hasher.combine(0)
      hasher.combine(key)
      hasher.combine(kind)
    case .addressable(let key, let kind, let identifier):
      hasher.combine(1)
      hasher.combine(key)
      hasher.combine(kind)
      hasher.combine(identifier.utf8.count)
      for byte in identifier.utf8 { hasher.combine(byte) }
    }
  }

  /// True when `candidate` replaces `stored` (newer, or as new with a lower id).
  public static func replaces(_ candidate: Event, _ stored: Event) -> Bool {
    candidate.createdAt > stored.createdAt || candidate.createdAt == stored.createdAt && candidate.id < stored.id
  }
}

extension ClosedRange where Bound == Int64 {
  /// Sorted, merged ranges; ranges that overlap or touch (`a.upperBound + 1 == b.lowerBound`) become one.
  public static func merged(_ ranges: [ClosedRange<Int64>]) -> [ClosedRange<Int64>] {
    var result: [ClosedRange<Int64>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = result.last, range.lowerBound <= last.upperBound &+ 1 {
        result[result.count - 1] = last.lowerBound...Swift.max(last.upperBound, range.upperBound)
      } else {
        result.append(range)
      }
    }
    return result
  }
}

extension ClosedRange where Bound == Int64 {
  /// The parts of the sorted, merged `ranges` outside `removed`.
  public static func cutting(_ removed: ClosedRange<Int64>, from ranges: [ClosedRange<Int64>]) -> [ClosedRange<Int64>] {
    ranges.flatMap { range -> [ClosedRange<Int64>] in
      guard range.overlaps(removed) else { return [range] }
      var kept: [ClosedRange<Int64>] = []
      if range.lowerBound < removed.lowerBound { kept.append(range.lowerBound...(removed.lowerBound - 1)) }
      if range.upperBound > removed.upperBound { kept.append((removed.upperBound + 1)...range.upperBound) }
      return kept
    }
  }
}

extension FilterShape {
  /// Whether one event can match both shapes: false only when ids, authors or kinds, which an event has one of each,
  /// are disjoint in both. Tags are not compared: an event can carry several values of one tag name (`p`, `e`, `t`), so
  /// disjoint tag values may still match one event. A withdrawal of coverage under one shape cuts every recorded shape
  /// that may hold the same events, since it does not say which events were missed.
  public func mayShareEvents(with other: FilterShape) -> Bool {
    if let ids, let otherIDs = other.ids, Set(ids).isDisjoint(with: otherIDs) { return false }
    if let authors, let otherAuthors = other.authors, Set(authors).isDisjoint(with: otherAuthors) { return false }
    if let kinds, let otherKinds = other.kinds, Set(kinds).isDisjoint(with: otherKinds) { return false }
    return true
  }
}
