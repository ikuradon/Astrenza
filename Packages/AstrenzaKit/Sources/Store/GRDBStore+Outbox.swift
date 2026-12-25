import Foundation
import GRDB
import NostrKit
import RelayCore
import StoreCore

// The outbox (`OutboxStore`): one row per event still on its way (migration v3).
extension GRDBStore: OutboxStore {
  public func insert(_ event: VerifiedEvent, outbox entry: OutboxEntry, dropping: [EventID]) throws -> InsertResult {
    try database.write { db in
      for id in dropping { try Self.deleteEntry(id, in: db) }
      let result = try Self.insert([event], from: nil, in: db)
      try db.execute(
        sql: """
          INSERT OR REPLACE INTO outbox (event_id, account, raw_json, created_at, planned, relays, broadcast)
          VALUES (?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          entry.id.hex, entry.account.hex, Data(entry.event.rawJSON), entry.createdAt, entry.isPlanned,
          try Self.encode(entry.relays), entry.isBroadcast,
        ])
      return result
    }
  }

  public func saveOutbox(_ entry: OutboxEntry) throws {
    try database.write { db in
      try db.execute(
        sql: "UPDATE outbox SET created_at = ?, planned = ?, relays = ? WHERE event_id = ?",
        arguments: [entry.createdAt, entry.isPlanned, try Self.encode(entry.relays), entry.id.hex])
    }
  }

  public func removeOutbox(_ id: EventID) throws {
    try database.write { try Self.deleteEntry(id, in: $0) }
  }

  public func discardOutbox(_ ids: [EventID]) throws {
    try database.write { db in
      for id in ids {
        try Self.deleteEntry(id, in: db)
        guard db.changesCount > 0 else { continue }
        try db.execute(sql: "DELETE FROM event_seen WHERE event_id = ?", arguments: [id.hex])
        try db.execute(sql: "DELETE FROM event WHERE id = ?", arguments: [id.hex])
      }
    }
  }

  public func outbox(account: PublicKey) throws -> [OutboxEntry] {
    let rows = try database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT raw_json, created_at, planned, relays, broadcast FROM outbox WHERE account = ?
          ORDER BY created_at, event_id
          """, arguments: [account.hex])
    }
    // A row that cannot be read keeps none of the others back.
    return rows.compactMap { row in
      guard let event = try? Self.decode(row["raw_json"]), let relays = try? Self.decodeRelays(row["relays"]) else {
        return nil
      }
      return OutboxEntry(
        event: event, createdAt: row["created_at"], relays: relays, isPlanned: row["planned"], account: account,
        isBroadcast: row["broadcast"])
    }
  }

  public func keep(_ delivery: Delivery, account: PublicKey) throws {
    try database.write { db in
      try Self.deleteEntry(delivery.id, in: db)
      try db.execute(
        sql: "INSERT OR REPLACE INTO delivery (event_id, account, ended_at, relays) VALUES (?, ?, ?, ?)",
        arguments: [delivery.id.hex, account.hex, delivery.endedAt, try Self.encode(delivery.relays)])
      try db.execute(
        sql: """
          DELETE FROM delivery WHERE event_id IN (
            SELECT event_id FROM delivery WHERE account = ? ORDER BY ended_at DESC, event_id LIMIT -1 OFFSET ?)
          """, arguments: [account.hex, Delivery.limit])
    }
  }

  public func deliveries(account: PublicKey) throws -> [Delivery] {
    let rows = try database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT event_id, ended_at, relays FROM delivery WHERE account = ? ORDER BY ended_at DESC, event_id",
        arguments: [account.hex])
    }
    return rows.compactMap { row in
      guard let id = EventID(hex: row["event_id"]), let relays = try? Self.decodeRelays(row["relays"]) else {
        return nil
      }
      return Delivery(id: id, relays: relays, endedAt: row["ended_at"])
    }
  }

  private static func deleteEntry(_ id: EventID, in db: Database) throws {
    try db.execute(sql: "DELETE FROM outbox WHERE event_id = ?", arguments: [id.hex])
  }

  /// One relay of the `relays` column.
  private struct RelayRow: Codable {
    let relay: String
    let progress: String
    let attempts: Int
    let notBefore: Int64
    let mayHold: Bool
    /// Rows written before there was one have none.
    let tookOnce: Bool?  // swiftlint:disable:this discouraged_optional_boolean
    let reason: String?
  }

  private static func encode(_ relays: [OutboxRelay]) throws -> Data {
    try JSONEncoder().encode(
      relays.map {
        RelayRow(
          relay: $0.relay.string, progress: $0.progress.rawValue, attempts: $0.attempts, notBefore: $0.notBefore,
          mayHold: $0.mayHold, tookOnce: $0.tookOnce, reason: $0.reason)
      })
  }

  private static func decodeRelays(_ data: Data) throws -> [OutboxRelay] {
    try JSONDecoder().decode([RelayRow].self, from: data).map { row in
      guard let progress = OutboxRelay.Progress(rawValue: row.progress) else {
        throw GRDBStoreError.undecodable("outbox progress \(row.progress)")
      }
      return OutboxRelay(
        relay: RelayURL(row.relay), progress: progress, attempts: row.attempts, notBefore: row.notBefore,
        mayHold: row.mayHold, tookOnce: row.tookOnce ?? false, reason: row.reason)
    }
  }
}

/// Where the composer was opened: each place keeps its own draft (spec W7).
public enum DraftPlace: Hashable, Sendable {
  case newPost
  case reply(to: EventID)
  case quote(of: EventID)

  /// The settings group the draft is kept in.
  var settingsName: String {
    switch self {
    case .newPost: Self.settingsPrefix + "new"
    case .reply(let id): Self.settingsPrefix + "reply/" + id.hex
    case .quote(let id): Self.settingsPrefix + "quote/" + id.hex
    }
  }

  static let settingsPrefix = "draft/"
}

// The composer's drafts, one `account_settings` row per account and place.
extension GRDBStore {
  private struct Draft: Codable {
    let text: String
  }

  /// Keeps the text as the draft of its place, instead of the one before. An empty text removes it.
  public func saveDraft(_ text: String, at place: DraftPlace, account: PublicKey) throws {
    guard !text.isEmpty else { return try removeDraft(at: place, account: account) }
    try saveAccountSettings(try JSONEncoder().encode(Draft(text: text)), name: place.settingsName, account: account)
  }

  /// The draft of the place, or nil without one.
  public func draft(at place: DraftPlace, account: PublicKey) throws -> String? {
    try accountSettings(name: place.settingsName, account: account)
      .map { try JSONDecoder().decode(Draft.self, from: $0).text }
  }

  /// How many drafts are kept, whatever their places.
  public func draftCount(account: PublicKey) throws -> Int {
    try database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM account_settings WHERE account = ? AND name LIKE ?",
        arguments: [account.hex, DraftPlace.settingsPrefix + "%"]) ?? 0
    }
  }

  public func removeDraft(at place: DraftPlace, account: PublicKey) throws {
    try removeAccountSettings(name: place.settingsName, account: account)
  }
}
