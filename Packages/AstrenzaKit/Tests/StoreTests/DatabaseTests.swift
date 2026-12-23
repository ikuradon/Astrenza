import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import StoreCore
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

  /// An account was removed while something still held its store: reads and writes fail, and no file comes back.
  @Test func aClosedStoreThrowsAndMakesNoFile() throws {
    let account = TestSigner(label: "closed-store").publicKey
    let file = URL.temporaryDirectory.appending(path: "closed-\(UUID().uuidString).sqlite")
    let store = try GRDBStore(path: file.path(percentEncoded: false))
    try store.saveDraft("a draft", at: .newPost, account: account)
    #expect(try store.draftCount(account: account) == 1)
    let held = store
    try store.close()
    try FileManager.default.removeItem(at: file)
    #expect(throws: (any Error).self) { try held.draft(at: .newPost, account: account) }
    #expect(throws: (any Error).self) { try held.saveDraft("another", at: .newPost, account: account) }
    #expect(throws: (any Error).self) { try held.events(matching: Filter(kinds: [1], limit: 1)) }
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
  }
}
