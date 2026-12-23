import AstrenzaCore
import Foundation
import GRDB
import NostrKit
import RelayCore
import StoreCore

/// How far an account has read a timeline.
public struct ReadMarker: Hashable, Sendable {
  public var eventID: EventID
  public var createdAt: Int64

  public init(eventID: EventID, createdAt: Int64) {
    self.eventID = eventID
    self.createdAt = createdAt
  }
}

/// The reading position restored on relaunch (decision 0002: only the anchor, event id and offset, is restored).
public struct TimelineAnchor: Hashable, Sendable {
  public var eventID: EventID
  /// The anchor row's offset from the ruler, in points.
  public var offset: Double

  public init(eventID: EventID, offset: Double) {
    self.eventID = eventID
    self.offset = offset
  }
}

// Read markers and anchors per account and timeline (`timeline` names the timeline, for example "home").
extension GRDBStore {
  public func saveReadMarker(_ marker: ReadMarker, account: PublicKey, timeline: String) throws {
    try database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO read_marker (account, timeline, event_id, created_at) VALUES (?, ?, ?, ?)",
        arguments: [account.hex, timeline, marker.eventID.hex, marker.createdAt])
    }
  }

  public func readMarker(account: PublicKey, timeline: String) throws -> ReadMarker? {
    let row = try database.read { db in
      try Row.fetchOne(
        db, sql: "SELECT event_id, created_at FROM read_marker WHERE account = ? AND timeline = ?",
        arguments: [account.hex, timeline])
    }
    guard let row else { return nil }
    return ReadMarker(eventID: try Self.eventID(row["event_id"]), createdAt: row["created_at"])
  }

  public func saveAnchor(_ anchor: TimelineAnchor, account: PublicKey, timeline: String) throws {
    try database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO timeline_anchor (account, timeline, event_id, offset_points) VALUES (?, ?, ?, ?)",
        arguments: [account.hex, timeline, anchor.eventID.hex, anchor.offset])
    }
  }

  public func anchor(account: PublicKey, timeline: String) throws -> TimelineAnchor? {
    let row = try database.read { db in
      try Row.fetchOne(
        db, sql: "SELECT event_id, offset_points FROM timeline_anchor WHERE account = ? AND timeline = ?",
        arguments: [account.hex, timeline])
    }
    guard let row else { return nil }
    return TimelineAnchor(eventID: try Self.eventID(row["event_id"]), offset: row["offset_points"])
  }

  /// Forgets where the account was in a timeline that is gone: its anchor and its read state.
  public func deletePlace(account: PublicKey, timeline: String) throws {
    try database.write { db in
      try db.execute(
        sql: "DELETE FROM timeline_anchor WHERE account = ? AND timeline = ?", arguments: [account.hex, timeline])
      for part in ["", Self.unreadUpper, Self.unreadLower] {
        try Self.write(nil, account: account, timeline: timeline + part, in: db)
      }
    }
  }

  static func eventID(_ hex: String) throws -> EventID {
    guard let id = EventID(hex: hex) else { throw GRDBStoreError.undecodable("event id \(hex)") }
    return id
  }
}

// The read state (`ReadStateStore`) in `read_marker` rows: the marker in the timeline's own row, the row
// `saveReadMarker(_:account:timeline:)` writes and `readMarker(account:timeline:)` reads, and the unread range's two
// ends in rows named after the timeline with `/unread-upper` and `/unread-lower` (no schema change). One write saves or
// removes all three, so a crash never leaves half a range.
extension GRDBStore: ReadStateStore {
  public func saveReadState(_ state: TimelineReadState, account: PublicKey, timeline: String) throws {
    try database.write { db in
      try Self.write(state.marker, account: account, timeline: timeline, in: db)
      try Self.write(state.unreadRange?.upper, account: account, timeline: timeline + Self.unreadUpper, in: db)
      try Self.write(state.unreadRange?.lower, account: account, timeline: timeline + Self.unreadLower, in: db)
    }
  }

  /// A range whose ends are not both stored, or not in order, reads as none: posts inside it then count as read, which
  /// loses an unread count but never a post.
  public func readState(account: PublicKey, timeline: String) throws -> TimelineReadState {
    try database.read { db in
      let marker = try Self.cursor(account: account, timeline: timeline, in: db)
      let upper = try Self.cursor(account: account, timeline: timeline + Self.unreadUpper, in: db)
      let lower = try Self.cursor(account: account, timeline: timeline + Self.unreadLower, in: db)
      let range = upper.flatMap { upper in lower.flatMap { UnreadRange(upper: upper, lower: $0) } }
      return TimelineReadState(marker: marker, unreadRange: range)
    }
  }

  static let unreadUpper = "/unread-upper"
  static let unreadLower = "/unread-lower"

  private static func write(_ cursor: TimelineCursor?, account: PublicKey, timeline: String, in db: Database) throws {
    if let cursor {
      try db.execute(
        sql: "INSERT OR REPLACE INTO read_marker (account, timeline, event_id, created_at) VALUES (?, ?, ?, ?)",
        arguments: [account.hex, timeline, cursor.id.hex, cursor.createdAt])
    } else {
      try db.execute(
        sql: "DELETE FROM read_marker WHERE account = ? AND timeline = ?", arguments: [account.hex, timeline])
    }
  }

  private static func cursor(account: PublicKey, timeline: String, in db: Database) throws -> TimelineCursor? {
    let row = try Row.fetchOne(
      db, sql: "SELECT event_id, created_at FROM read_marker WHERE account = ? AND timeline = ?",
      arguments: [account.hex, timeline])
    guard let row else { return nil }
    // Through `DatabaseValue`: a row subscript to a non-optional type traps on a value it cannot convert.
    guard let createdAt = Int64.fromDatabaseValue(row["created_at"]),
      let hex = String.fromDatabaseValue(row["event_id"])
    else { throw GRDBStoreError.undecodable("read marker \(timeline)") }
    return TimelineCursor(createdAt: createdAt, id: try eventID(hex))
  }
}

// Learned relay limits (`LearnedLimits`, persisted per relay by the shell). Times are stored as wall-clock Unix seconds
// and converted by the caller, which knows both clocks (decision 0002, M2b-3 note).
extension GRDBStore {
  /// Replaces the stored limits of the relay. `wallClock` converts a monotonic instant to Unix seconds.
  public func saveLearnedLimits(_ learned: LearnedLimits, relay: RelayURL, wallClock: (Instant) -> Int64) throws {
    var rows: [LearnedRow] = []
    func time(_ entry: LearnedLimits.Entry) -> Int64? { learned.learnedAt[entry].map(wallClock) }
    if let cap = learned.concurrencyCap {
      rows.append(LearnedRow(entry: "concurrency-cap", value: cap, learnedAt: time(.concurrencyCap)))
    }
    for (type, level) in learned.rateLevel {
      rows.append(LearnedRow(entry: "rate:" + type, value: level, learnedAt: nil))
    }
    for (shape, count) in learned.refusedShapes {
      rows.append(
        LearnedRow(entry: "shape:" + (try Self.text(of: shape)), value: count, learnedAt: time(.shape(shape))))
    }
    for relayClass in learned.classes {
      rows.append(LearnedRow(entry: "class:" + relayClass.rawValue, value: 0, learnedAt: time(.relayClass(relayClass))))
    }
    try database.write { db in
      try db.execute(sql: "DELETE FROM learned_limit WHERE relay = ?", arguments: [relay.string])
      let statement = try db.cachedStatement(
        sql: "INSERT INTO learned_limit (relay, entry, value, learned_at) VALUES (?, ?, ?, ?)")
      for row in rows { try statement.execute(arguments: [relay.string, row.entry, row.value, row.learnedAt]) }
    }
  }

  /// One `learned_limit` row.
  private struct LearnedRow {
    let entry: String
    let value: Int
    let learnedAt: Int64?
  }

  /// The stored limits of the relay, or nil when none are stored. `monotonic` converts Unix seconds back to an instant
  /// of the current monotonic clock. Entries this version does not know are skipped.
  public func learnedLimits(relay: RelayURL, monotonic: (Int64) -> Instant) throws -> LearnedLimits? {
    let rows = try database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT entry, value, learned_at FROM learned_limit WHERE relay = ? ORDER BY entry",
        arguments: [relay.string])
    }
    guard !rows.isEmpty else { return nil }
    var learned = LearnedLimits()
    for row in rows {
      let entry: String = row["entry"]
      let value: Int = row["value"]
      let learnedAt = (row["learned_at"] as Int64?).map(monotonic)
      var dated: LearnedLimits.Entry?
      if entry == "concurrency-cap" {
        learned.concurrencyCap = value
        dated = .concurrencyCap
      } else if entry.hasPrefix("rate:") {
        learned.rateLevel[String(entry.dropFirst("rate:".count))] = value
      } else if entry.hasPrefix("shape:") {
        let shape = try Self.shape(String(entry.dropFirst("shape:".count)))
        learned.refusedShapes[shape] = value
        dated = .shape(shape)
      } else if entry.hasPrefix("class:"), let relayClass = RelayClass(rawValue: String(entry.dropFirst(6))) {
        learned.classes.insert(relayClass)
        dated = .relayClass(relayClass)
      }
      if let dated, let learnedAt { learned.learnedAt[dated] = learnedAt }
    }
    return learned
  }
}

// Settings per account, as JSON per settings group (the `account_settings` table, migration v2). The store keeps the
// bytes; their owner (the sync shell's `SyncSettings`) encodes, decodes and validates them.
extension GRDBStore {
  public func saveAccountSettings(_ value: Data, name: String, account: PublicKey) throws {
    try database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO account_settings (account, name, value) VALUES (?, ?, ?)",
        arguments: [account.hex, name, value])
    }
  }

  /// The stored settings group, or nil when none was saved.
  public func accountSettings(name: String, account: PublicKey) throws -> Data? {
    try database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT value FROM account_settings WHERE account = ? AND name = ?", arguments: [account.hex, name])
    }
  }

  public func removeAccountSettings(name: String, account: PublicKey) throws {
    try database.write { db in
      try db.execute(
        sql: "DELETE FROM account_settings WHERE account = ? AND name = ?", arguments: [account.hex, name])
    }
  }
}
