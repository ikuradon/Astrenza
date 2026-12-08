import GRDB
import Testing

@testable import Store

struct DatabaseTests {
  /// The queries use SQLite's JSON functions (`json_each`) for long id, author and kind lists.
  @Test func theLinkedSQLiteHasTheJSONFunctions() throws {
    let store = try GRDBStore()
    let version = try store.database.read { try String.fetchOne($0, sql: "SELECT sqlite_version()") }
    let parts = (version ?? "").split(separator: ".").compactMap { Int($0) }
    #expect(parts.lexicographicallyPrecedes([3, 38]) == false, "SQLite \(version ?? "?")")
    let values = try store.database.read {
      try Int.fetchAll($0, sql: "SELECT value FROM json_each(?) ORDER BY value", arguments: ["[3,1,2]"])
    }
    #expect(values == [1, 2, 3])
  }
}
