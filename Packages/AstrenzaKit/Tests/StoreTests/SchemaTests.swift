import Foundation
import GRDB
import Testing

@testable import Store

struct SchemaTests {
  @Test func theMigrationsBuildTheSchemaFromAnEmptyDatabase() throws {
    let database = try DatabaseQueue()
    let empty = try database.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master") }
    #expect(empty.isEmpty)
    try Schema.migrator.migrate(database)
    let applied = try database.read { try Schema.migrator.appliedIdentifiers($0) }
    #expect(applied == ["v1"])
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
    #expect(applied == ["v1"])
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
}
