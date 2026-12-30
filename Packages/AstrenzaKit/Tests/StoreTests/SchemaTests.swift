import Foundation
import GRDB
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

struct SchemaTests {
  @Test func theMigrationsBuildTheSchemaFromAnEmptyDatabase() throws {
    let database = try DatabaseQueue()
    let empty = try database.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master") }
    #expect(empty.isEmpty)
    try Schema.migrator.migrate(database)
    let applied = try database.read { try Schema.migrator.appliedIdentifiers($0) }
    #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6", "v7"])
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
        "event_tag_by_event", "deletion_by_id", "deletion_by_coordinate", "deletion_by_event", "search_found_by_event",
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
    #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6", "v7"])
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
    try Schema.migrator.migrate(database, upTo: "v2")
    let v2Schema = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    #expect(Set(v1Schema).isSubset(of: Set(v2Schema)))
    #expect(v2Schema.count == v1Schema.count + 1 && v2Schema.contains { $0.contains("account_settings") })
    #expect(try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event") } == 1)
    #expect(try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_seen") } == 1)
  }

  /// v3 only adds the outbox: a database at v2 with data keeps every row and its schema.
  @Test func v3AddsTheOutboxToAPopulatedV2DatabaseAndChangesNothingElse() throws {
    let database = try DatabaseQueue()
    try Schema.migrator.migrate(database, upTo: "v2")
    try database.write { db in
      try db.execute(
        sql: "INSERT INTO event (id, pubkey, kind, created_at, raw_json) VALUES (?, ?, 1, 10, x'7b7d')",
        arguments: [String(repeating: "ab", count: 32), TestSigner(label: "schema-v2").publicKey.hex])
      try db.execute(sql: "INSERT INTO account_settings (account, name, value) VALUES ('a', 'sync', x'7b7d')")
    }
    let v2Schema = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    try Schema.migrator.migrate(database, upTo: "v3")
    let v3Schema = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    #expect(Set(v2Schema).isSubset(of: Set(v3Schema)))
    #expect(v3Schema.count == v2Schema.count + 1 && v3Schema.contains { $0.contains("outbox") })
    #expect(try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event") } == 1)
    #expect(try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM account_settings") } == 1)
  }

  /// v4 only adds the messages' tables: a database at v3 keeps its schema.
  @Test func v4AddsTheMessagesAndChangesNothingElse() throws {
    let database = try DatabaseQueue()
    try Schema.migrator.migrate(database, upTo: "v3")
    let v3Schema = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    try Schema.migrator.migrate(database, upTo: "v4")
    let v4Schema = try database.read { try String.fetchAll($0, sql: Self.schemaSQL) }
    #expect(Set(v3Schema).isSubset(of: Set(v4Schema)) && v4Schema.count == v3Schema.count + 2)
  }

  /// What waits in the outbox when the app is updated is still what the account wrote.
  @Test func v5KeepsWhatWaitsInTheOutbox() throws {
    let database = try DatabaseQueue()
    try Schema.migrator.migrate(database, upTo: "v4")
    let written = TestSigner(label: "schema-v5").sign(createdAt: 20, kind: 1, content: "waiting")
    let relays = #"[{"relay":"wss://a.example.com","progress":"waiting","attempts":2,"notBefore":30,"mayHold":true}]"#
    try database.write { db in
      try db.execute(
        sql: "INSERT INTO outbox (event_id, account, raw_json, created_at, planned, relays) VALUES (?, ?, ?, 20, 1, ?)",
        arguments: [written.id.hex, written.pubkey.hex, Data(written.rawJSON), Data(relays.utf8)])
    }
    let store = try GRDBStore(database: database)
    let relay = OutboxRelay(relay: RelayURL("wss://a.example.com"), attempts: 2, notBefore: 30, mayHold: true)
    let entry = OutboxEntry(event: written, createdAt: 20, relays: [relay], isPlanned: true)
    #expect(try store.outbox(account: written.pubkey) == [entry])
  }

  /// The in-place rollback of decision 0004: an older build whose migrator knows only v1 opens a store a later build
  /// migrated, and leaves the tables and markers it does not know in place; a later build reads the settings and the
  /// outbox again.
  @Test func anOlderBuildOpensANewerStoreAndALaterBuildReadsItsSettingsAndOutbox() throws {
    let name = "store-rollback-\(UUID().uuidString).sqlite"
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(name).path
    defer { try? FileManager.default.removeItem(atPath: path) }
    let account = TestSigner(label: "rollback-account")
    let event = account.sign(createdAt: 10, kind: 1, content: "rollback")
    do {
      let store = try GRDBStore(path: path)
      _ = try store.ingest([event], from: RelayURL("wss://rollback.example.com"))
      try store.saveAccountSettings(Data("settings".utf8), name: "sync", account: account.publicKey)
      let written = try #require(VerifiedEvent(verifying: account.sign(createdAt: 20, kind: 1, content: "waiting")))
      _ = try store.insert(
        written, outbox: OutboxEntry(event: written.event, createdAt: 20, relays: [], isPlanned: false), dropping: [])
    }
    do {
      var older = DatabaseMigrator()
      older.registerMigration("v1", migrate: Schema.v1)
      let database = try DatabaseQueue(path: path)
      try older.migrate(database)
      let applied = try database.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations") }
      #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6", "v7"], "the later markers stay")
      let tables = try database.read {
        try String.fetchAll(
          $0, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'account_settings'")
      }
      #expect(tables == ["account_settings"], "the settings table stays")
      #expect(try database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event") } == 2)
    }
    let reopened = try GRDBStore(path: path)
    #expect(try reopened.accountSettings(name: "sync", account: account.publicKey) == Data("settings".utf8))
    #expect(try reopened.event(id: event.id) != nil)
    #expect(try reopened.outbox(account: account.publicKey).map(\.event.content) == ["waiting"])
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
