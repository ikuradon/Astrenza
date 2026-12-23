import Foundation
import GRDB
import NostrKit
import StoreCore

/// What came of one event that may hold a direct message.
public struct OpenedMessage: Hashable, Sendable {
  public enum Result: Hashable, Sendable {
    /// The message, sealed by the caller: nothing decrypted comes into this store.
    case sealed(Data)
    /// Why there is none: a word of the caller's that says nothing of the content.
    case none(problem: String)
  }

  public let event: EventID
  public let result: Result

  public init(event: EventID, result: Result) {
    self.event = event
    self.result = result
  }
}

/// A message the account wrote, until its own copy came back.
public struct OutgoingMessage: Hashable, Sendable {
  /// A name of the caller's that says nothing of the message.
  public let id: String
  public let sealed: Data

  public init(id: String, sealed: Data) {
    self.id = id
    self.sealed = sealed
  }
}

// Direct messages (migration v4): the wraps (kind 1059) and the older kind 4 are events like all others; what was
// decrypted of them is a cache beside them, sealed.
extension GRDBStore {
  /// Events that may hold a message for the account and were not looked at yet, the newest first. A wrap the account
  /// made for somebody else is none: only they can open it.
  public func unopenedMessages(account: PublicKey, limit: Int) throws -> [Event] {
    let rows = try database.read { db in
      try Data.fetchAll(
        db,
        sql: """
          SELECT raw_json FROM event
          WHERE kind IN (4, 1059) AND NOT EXISTS (SELECT 1 FROM message WHERE event_id = event.id)
            AND ((kind = 4 AND pubkey = :account) OR EXISTS (
              SELECT 1 FROM event_tag WHERE event_seq = event.seq AND name = 'p' AND value = :account))
          ORDER BY created_at DESC, id LIMIT :limit
          """, arguments: ["account": account.hex, "limit": limit])
    }
    return rows.compactMap { try? Self.decode($0) }
  }

  /// Keeps what came of these events, and the settings group `name` with it, in one write. An event that is gone
  /// meanwhile is passed.
  public func save(_ opened: [OpenedMessage], settings value: Data, name: String, account: PublicKey) throws {
    try database.write { db in
      for message in opened {
        let (problem, sealed): (String?, Data?) =
          switch message.result {
          case .sealed(let data): (nil, data)
          case .none(let problem): (problem, nil)
          }
        try db.execute(
          sql: """
            INSERT OR REPLACE INTO message (event_id, problem, sealed)
            SELECT id, ?, ? FROM event WHERE id = ?
            """, arguments: [problem, sealed, message.event.hex])
      }
      try Self.save(settings: value, name: name, account: account, in: db)
    }
  }

  private static func save(settings value: Data, name: String, account: PublicKey, in db: Database) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO account_settings (account, name, value) VALUES (?, ?, ?)",
      arguments: [account.hex, name, value])
  }

  /// Keeps what the account wrote, and the settings group `name` with it (its draft is gone), in one write.
  public func save(_ message: OutgoingMessage, settings value: Data, name: String, account: PublicKey) throws {
    try database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO message_outgoing (id, sealed) VALUES (?, ?)",
        arguments: [message.id, message.sealed])
      try Self.save(settings: value, name: name, account: account, in: db)
    }
  }

  public func removeOutgoing(_ id: String) throws {
    try database.write { try $0.execute(sql: "DELETE FROM message_outgoing WHERE id = ?", arguments: [id]) }
  }

  public func outgoingMessages() throws -> [OutgoingMessage] {
    try database.read { db in
      try Row.fetchAll(db, sql: "SELECT id, sealed FROM message_outgoing").map {
        OutgoingMessage(id: $0["id"], sealed: $0["sealed"])
      }
    }
  }

  /// The next sealed messages after this event's, in the order of the events' ids, or the first ones: all together may
  /// be more than a device wants in memory, and opening them inside the read would keep Home waiting for the store.
  public func sealedMessages(after event: EventID?, limit: Int) throws -> [(event: EventID, sealed: Data)] {
    try database.read { db in
      try Row.fetchAll(
        db,
        sql: "SELECT event_id, sealed FROM message WHERE sealed IS NOT NULL AND event_id > ? ORDER BY event_id LIMIT ?",
        arguments: [event?.hex ?? "", limit]
      ).compactMap { row in EventID(hex: row["event_id"]).map { ($0, row["sealed"]) } }
    }
  }

  /// Deletes everything that was decrypted, what the account wrote and is not done with, and the settings group `name`.
  /// The events stay.
  public func forgetMessages(settings name: String, account: PublicKey) throws {
    try database.write { db in
      try db.execute(sql: "DELETE FROM message; DELETE FROM message_outgoing")
      try db.execute(
        sql: "DELETE FROM account_settings WHERE account = ? AND name = ?", arguments: [account.hex, name])
    }
  }

  public func sealedMessage(of event: EventID) throws -> Data? {
    try database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT sealed FROM message WHERE event_id = ? AND sealed IS NOT NULL", arguments: [event.hex])
    }
  }

  /// These events are to be looked at again.
  public func forgetOpened(_ events: [EventID]) throws {
    try database.write { db in
      for id in events { try db.execute(sql: "DELETE FROM message WHERE event_id = ?", arguments: [id.hex]) }
    }
  }

  /// How many events held no message, by why.
  public func messageProblems() throws -> [String: Int] {
    let rows = try database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT problem, COUNT(*) AS count FROM message WHERE problem IS NOT NULL GROUP BY problem")
    }
    return Dictionary(uniqueKeysWithValues: rows.map { ($0["problem"], $0["count"]) })
  }
}
