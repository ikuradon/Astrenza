import GRDB
import NostrKit
import RelayCore
import StoreCore

/// What relays found for the searches of the user's timelines (decision 0005, section 4): which events, by relay and by
/// all that was asked for. No second copy of them, and none of a timeline.
extension GRDBStore {
  /// A timeline asks these relays for the search from now on: what they find is noted, and what was read there claimed.
  public func noteSearch(_ search: TimelineSearch, on relays: [RelayURL]) throws {
    let shape = try Self.text(of: search.shape)
    try database.write { db in
      for relay in relays {
        try db.execute(
          sql: "INSERT OR IGNORE INTO search (account, shape, relay) VALUES (?, ?, ?)",
          arguments: [search.account.hex, shape, relay.string])
      }
    }
  }

  /// `insert(_:from:)` where the relay sent `found` for a search: the note of each, also of one stored before, is written
  /// with it. Nothing is noted for a search no timeline asks for any more.
  public func insert(
    _ events: [VerifiedEvent], from relay: RelayURL, noting found: [EventID], for search: TimelineSearch
  ) throws -> InsertResult {
    let shape = try Self.text(of: search.shape)
    return try database.write { db in
      let result = try Self.insert(events, from: relay, in: db)
      let id = try Int64.fetchOne(
        db, sql: "SELECT id FROM search WHERE account = ? AND shape = ? AND relay = ?",
        arguments: [search.account.hex, shape, relay.string])
      guard let id else { return result }
      let note = try db.cachedStatement(
        sql: "INSERT OR IGNORE INTO search_found (search_id, event_seq) SELECT ?, seq FROM event WHERE id = ?")
      for event in found { try note.execute(arguments: [id, event.hex]) }
      return result
    }
  }

  /// What was found and claimed for the account's other searches goes: no timeline has them any more. `kept`: the
  /// relays of those that stay.
  public func dropSearches(of account: PublicKey, besides kept: [TimelineSearch: Set<RelayURL>]) throws {
    let kept = try kept.reduce(into: [String: Set<String>]()) { kept, search in
      guard search.key.account == account else { return }
      kept[try Self.text(of: search.key.shape), default: []].formUnion(search.value.map(\.string))
    }
    try database.write { db in
      let rows = try Row.fetchAll(
        db, sql: "SELECT shape, relay FROM search WHERE account = ?", arguments: [account.hex])
      for row in rows {
        let (shape, relay) = (row["shape"] as String, row["relay"] as String)
        if kept[shape]?.contains(relay) != true { try Self.drop(shape, relay: relay, account: account, in: db) }
      }
    }
  }

  /// The relay turned out not to search: what it sent for the words is no find, and nothing late becomes one. A timeline
  /// that starts notes the search again.
  public func dropSearch(_ search: TimelineSearch, on relay: RelayURL) throws {
    let shape = try Self.text(of: search.shape)
    try database.write { try Self.drop(shape, relay: relay.string, account: search.account, in: $0) }
  }

  /// The notes go with their search.
  private static func drop(_ shape: String, relay: String, account: PublicKey, in db: Database) throws {
    for table in ["coverage", "filter_shape", "search"] {
      try db.execute(
        sql: "DELETE FROM \(table) WHERE account = ? AND relay = ? AND shape = ?",
        arguments: [account.hex, relay, shape])
    }
  }

  public func sent(_ ids: [EventID], as sent: SentFilter) throws -> Set<EventID> {
    let sender = try sent.search.map { try Self.found(for: $0, by: sent.relays) } ?? Self.seen(on: sent.relays)
    let sql = "SELECT id FROM event WHERE id IN (SELECT value FROM json_each(?)) AND \(sender.condition)"
    return try database.read { db in
      let found = try String.fetchAll(db, sql: sql, arguments: [Self.json(ids.map(\.hex))] + sender.arguments)
      return Set(try found.map(Self.eventID))
    }
  }

  /// Noted for the search by one of the relays.
  static func found(for search: TimelineSearch, by relays: Set<RelayURL>) throws -> KeysetSQL {
    KeysetSQL(
      condition: """
        event.seq IN (SELECT event_seq FROM search_found WHERE search_id IN (
        SELECT id FROM search WHERE account = ? AND shape = ? AND relay IN (\(databaseQuestionMarks(count: relays.count)))))
        """,
      arguments: [search.account.hex, try text(of: search.shape)]
        + StatementArguments(relays.sorted().map(\.string)))
  }

  /// Whether what is read for the shape may be claimed: for a search only while its finds are noted, or a timeline would
  /// skip what it does not have.
  static func keeps(_ shape: FilterShape, relay: RelayURL, account: PublicKey, in db: Database) throws -> Bool {
    guard shape.search != nil else { return true }
    return try Bool.fetchOne(
      db, sql: "SELECT EXISTS (SELECT 1 FROM search WHERE account = ? AND shape = ? AND relay = ?)",
      arguments: [account.hex, try text(of: shape), relay.string]) == true
  }

  /// The newest second of the events that go which a relay found for the search; nil: none did.
  static func newestGone(foundFor shape: String, in db: Database) throws -> Int64? {
    try Int64.fetchOne(
      db,
      sql: """
        SELECT MAX(event.created_at) FROM search JOIN search_found ON search_found.search_id = search.id
        JOIN event ON event.seq = search_found.event_seq
        WHERE search.shape = ? AND event.seq IN (SELECT seq FROM temp.evicting)
        """, arguments: [shape])
  }
}
