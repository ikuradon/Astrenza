import NostrKit

/// A post's place in a timeline's order, the order `EventStore.events(matching:)` lists: newer first, and on one
/// `created_at` the lower id first, ids compared by their bytes.
public struct TimelineCursor: Hashable, Sendable {
  public var createdAt: Int64
  public var id: EventID

  public init(createdAt: Int64, id: EventID) {
    self.createdAt = createdAt
    self.id = id
  }

  public init(_ event: Event) {
    self.init(createdAt: event.createdAt, id: event.id)
  }

  /// True when `self` lists above `other`. Ids compare by the bytes of their lowercase hex, which order as the raw
  /// bytes do and as SQLite's binary collation orders the stored `id` column.
  public func lists(before other: TimelineCursor) -> Bool {
    createdAt != other.createdAt
      ? createdAt > other.createdAt : id.hex.utf8.lexicographicallyPrecedes(other.id.hex.utf8)
  }
}

/// Which way a page reads from its cursor.
public enum TimelineDirection: Hashable, Sendable {
  /// Down the order, newest first: the posts below the cursor (with no cursor, from the newest post).
  case older
  /// Up the order, oldest first: the posts above the cursor (with no cursor, from the oldest post).
  case newer
}

/// The posts strictly between two places of the order. A missing end leaves that side open.
public struct TimelineRange: Hashable, Sendable {
  /// The newer end: the range holds only posts below it.
  public var upper: TimelineCursor?
  /// The older end: the range holds only posts above it.
  public var lower: TimelineCursor?

  public init(upper: TimelineCursor? = nil, lower: TimelineCursor? = nil) {
    self.upper = upper
    self.lower = lower
  }

  public func contains(_ cursor: TimelineCursor) -> Bool {
    (upper.map { $0.lists(before: cursor) } ?? true) && (lower.map { cursor.lists(before: $0) } ?? true)
  }
}

/// Posts the reader has not been shown although they are older than the read marker: the posts strictly between its
/// two ends, both of them posts the reader has seen.
public struct UnreadRange: Hashable, Sendable {
  public let upper: TimelineCursor
  public let lower: TimelineCursor

  /// Nil unless `upper` lists above `lower`: a range whose ends met has ended.
  public init?(upper: TimelineCursor, lower: TimelineCursor) {
    guard upper.lists(before: lower) else { return nil }
    self.upper = upper
    self.lower = lower
  }

  public var range: TimelineRange { TimelineRange(upper: upper, lower: lower) }
}

/// What an account has read of a timeline: the read marker (it and every post below it are read, unless inside the
/// unread range) and the unread range.
public struct TimelineReadState: Hashable, Sendable {
  public var marker: TimelineCursor?
  public var unreadRange: UnreadRange?

  public init(marker: TimelineCursor? = nil, unreadRange: UnreadRange? = nil) {
    self.marker = marker
    self.unreadRange = unreadRange
  }
}

/// The read state per account and timeline (`timeline` names it, for example "home").
public protocol ReadStateStore {
  /// Replaces the stored read state with `state` in one write: a part that is nil is removed, so the read marker and
  /// both ends of the unread range are saved or removed together.
  mutating func saveReadState(_ state: TimelineReadState, account: PublicKey, timeline: String) throws
  /// The stored read state; empty when none was saved.
  func readState(account: PublicKey, timeline: String) throws -> TimelineReadState
}

/// The timeline reads over events in memory: the in-memory store's, and the defaults of `EventStore` built on
/// `events(matching:)`. A count reads events its caller already rid of those their author deleted.
extension Sequence<Event> {
  func timelinePage(
    matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) -> [Event] {
    guard limit > 0 else { return [] }
    let past = self.filter { event in
      guard filter.matches(event) else { return false }
      guard let cursor else { return true }
      let place = TimelineCursor(event)
      if inclusive, place == cursor { return true }
      return direction == .older ? cursor.lists(before: place) : place.lists(before: cursor)
    }
    let sorted = past.sorted { lhs, rhs in
      direction == .older
        ? TimelineCursor(lhs).lists(before: TimelineCursor(rhs))
        : TimelineCursor(rhs).lists(before: TimelineCursor(lhs))
    }
    return Array(sorted.prefix(limit))
  }

  func timelineCount(
    matching filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?,
    unreadRange: UnreadRange?, cap: Int
  ) -> Int {
    guard cap > 0 else { return 0 }
    var count = 0
    for event in self where filter.matches(event) {
      let place = TimelineCursor(event)
      guard range.contains(place), TimelineReads.isUnread(place, newerThan: marker, unreadRange: unreadRange) else {
        continue
      }
      count += 1
      if count == cap { break }
    }
    return count
  }
}

enum TimelineReads {
  /// With neither a marker nor a range every post counts; otherwise a post newer than the marker or inside the range.
  static func isUnread(_ place: TimelineCursor, newerThan marker: TimelineCursor?, unreadRange: UnreadRange?) -> Bool {
    guard marker != nil || unreadRange != nil else { return true }
    return (marker.map { place.lists(before: $0) } ?? false) || (unreadRange?.range.contains(place) ?? false)
  }

  /// The posts each deletion request (kind 5, NIP-09) names in an `e` tag, with the request's author: a post counts as
  /// deleted only when its own author asked, as the home materializer applies deletions.
  static func deletionTargets(_ deletions: some Sequence<Event>) -> [EventID: Set<PublicKey>] {
    var targets: [EventID: Set<PublicKey>] = [:]
    for deletion in deletions where deletion.kind == 5 {
      for tag in deletion.tags where tag.name == "e" {
        guard let id = tag.value.flatMap(EventID.init(hex:)) else { continue }
        targets[id, default: []].insert(deletion.pubkey)
      }
    }
    return targets
  }
}
