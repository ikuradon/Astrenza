import Foundation
import GRDB
import NostrTestSupport
import Testing

@testable import Store

struct SchemaTests {
  @Test func theMigrationsBuildTheSchemaFromAnEmptyDatabase() throws {
    let database = try DatabaseQueue()
    let empty = try database.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master") }
    #expect(empty.isEmpty)
    try Schema.migrator.migrate(database)
    let applied = try database.read { try Schema.migrator.appliedIdentifiers($0) }
    #expect(applied == ["v1", "v2"])
    #expect(try database.read { try Schema.migrator.hasCompletedMigrations($0) })
    let tables = try database.read {
      try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'grdb_%'")
    }
    #expect(Set(tables) == Set(Schema.tables))
    let indexes = try database.read {
      try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND sql IS NOT NULL")
    }
    #expect(
      Set(indexes) == [
        "event_by_time", "event_by_author", "event_by_kind", "event_by_replace_key", "event_tag_by_value",
        "event_tag_by_event", "deletion_by_id", "deletion_by_coordinate", "deletion_by_event",
      ])
  }

  static let schemaSQL = "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name"

  @Test func migratingAgainChangesNothing() throws {
    let database = try DatabaseQueue()
    try Schema.migrator.migrate(database)
    let before = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    try Schema.migrator.migrate(database)
    _ = try GRDBStore(database: database)
    let after = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    #expect(before == after)
  }

  @Test func aStoreOnAFileKeepsItsSchemaAcrossOpens() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("store-schema-\(UUID().uuidString).sqlite")
      .path
    defer { try? FileManager.default.removeItem(atPath: path) }
    _ = try GRDBStore(path: path)
    let reopened = try GRDBStore(path: path)
    let applied = try reopened.database.read { try Schema.migrator.appliedIdentifiers($0) }
    #expect(applied == ["v1", "v2"])
  }

  @Test func foreignKeysAreEnforced() throws {
    let store = try GRDBStore()
    #expect(try store.database.read { try Bool.fetchOne($0, sql: "PRAGMA foreign_keys") } == true)
    #expect(throws: DatabaseError.self) {
      try store.database.write {
        try $0.execute(sql: "INSERT INTO event_tag (event_seq, name, value) VALUES (1, 'e', 'x')")
      }
    }
  }

  /// v2 only adds the settings table: a database at v1 with data keeps every row and its schema of the v1 tables.
  @Test func v2AddsTheSettingsTableToAPopulatedV1DatabaseAndChangesNothingElse() throws {
    let database = try DatabaseQueue()
    try Schema.migrator.migrate(database, upTo: "v1")
    let author = TestSigner(label: "schema-v1")
    try database.write { db in
      try db.execute(
        sql: "INSERT INTO event (id, pubkey, kind, created_at, raw_json) VALUES (?, ?, 1, 10, x'7b7d')",
        arguments: [String(repeating: "ab", count: 32), author.publicKey.hex])
      try db.execute(sql: "INSERT INTO event_seen (event_id, relay) VALUES ('x', 'wss://v1.example')")
    }
    let v1Schema = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    try Schema.migrator.migrate(database)
    let v2Schema = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    #expect(Set(v1Schema).isSubset(of: Set(v2Schema)))
    #expect(v2Schema.count == v1Schema.count + 1 && v2Schema.contains { $0.contains("account_settings") })
    #expect(try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event") } == 1)
    #expect(try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_seen") } == 1)
  }

  @Test func accountSettingsArePerAccountAndName() throws {
    let store = try GRDBStore()
    let account = TestSigner(label: "settings-account").publicKey
    let other = TestSigner(label: "settings-other").publicKey
    #expect(try store.accountSettings(name: "sync", account: account) == nil)
    try store.saveAccountSettings(Data("one".utf8), name: "sync", account: account)
    try store.saveAccountSettings(Data("two".utf8), name: "sync", account: account)
    #expect(try store.accountSettings(name: "sync", account: account) == Data("two".utf8), "a save replaces")
    #expect(try store.accountSettings(name: "sync", account: other) == nil)
    #expect(try store.accountSettings(name: "other", account: account) == nil)
  }
}
