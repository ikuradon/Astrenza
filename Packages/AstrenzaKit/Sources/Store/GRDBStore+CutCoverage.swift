import Foundation
import GRDB
import NostrKit
import RelayCore
import StoreCore

// Whose coverage clean-ups cut (`CutCoverage`), as `account_settings` rows: one with the second for all, which every step
// writes, and one for each relay with the shapes, which changes only when somebody joins them. Not in the coverage
// itself: nothing in there may claim a second whose events are gone.
extension GRDBStore {
  private static let cutSecond = "cut-coverage"
  private static func cutShapes(on relay: String) -> String { "\(cutSecond)/\(relay)" }

  public func cutCoverage(relay: RelayURL, account: PublicKey) throws -> CutCoverage? {
    try database.read { try Self.cutCoverage(relay: relay, account: account, in: $0) }
  }

  static func cutCoverage(relay: RelayURL, account: PublicKey, in db: Database) throws -> CutCoverage? {
    try cutCoverage(relays: [relay], account: account, in: db)[relay]
  }

  /// One short read for a store nothing was deleted from, as a launch waits for it.
  static func cutCoverage(
    relays: [RelayURL], account: PublicKey, in db: Database
  ) throws -> [RelayURL: CutCoverage] {
    guard let through = try setting(cutSecond, of: account.hex, in: db).flatMap(TimelineDepth.second) else {
      return [:]
    }
    var cuts: [RelayURL: CutCoverage] = [:]
    for relay in relays {
      let shapes = try storedCut(on: relay.string, of: account.hex, in: db)
      if !shapes.isEmpty { cuts[relay] = CutCoverage(through: through, shapes: shapes) }
    }
    return cuts
  }

  /// A step cut these shapes of people, by account and relay, and deleted up to `through`. The second counts for
  /// everybody cut before too: what lies below it is history.
  static func noteCut(_ cut: [String: [String: [FilterShape]]], through: Int64, in db: Database) throws {
    for (account, relays) in cut {
      for (relay, shapes) in relays {
        let stored = try storedCut(on: relay, of: account, in: db)
        let merged = merged(stored.union(shapes))
        guard merged != stored else { continue }
        try save(JSONEncoder().encode(merged.map(text)), as: cutShapes(on: relay), of: account, in: db)
      }
    }
    let before = try String.fetchAll(
      db, sql: "SELECT account FROM account_settings WHERE name = ?", arguments: [cutSecond])
    for account in Set(before).union(cut.keys) {
      let second = try setting(cutSecond, of: account, in: db).flatMap(TimelineDepth.second) ?? .min
      if through > second { try save(TimelineDepth.value(through), as: cutSecond, of: account, in: db) }
    }
  }

  /// One shape for all people of the same kinds: the store has one for every group it ever asked for together.
  private static func merged(_ shapes: Set<FilterShape>) -> Set<FilterShape> {
    let groups = Dictionary(grouping: shapes, by: \.kinds)
    return Set(groups.map { kinds, shapes in Filter(authors: shapes.flatMap { $0.authors ?? [] }, kinds: kinds).shape })
  }

  private static func storedCut(on relay: String, of account: String, in db: Database) throws -> Set<FilterShape> {
    let texts = try setting(cutShapes(on: relay), of: account, in: db)
      .flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    return Set((texts ?? []).compactMap { try? shape($0) })
  }

  private static func setting(_ name: String, of account: String, in db: Database) throws -> Data? {
    try Data.fetchOne(
      db, sql: "SELECT value FROM account_settings WHERE account = ? AND name = ?", arguments: [account, name])
  }

  private static func save(_ value: Data, as name: String, of account: String, in db: Database) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO account_settings (account, name, value) VALUES (?, ?, ?)",
      arguments: [account, name, value])
  }
}
