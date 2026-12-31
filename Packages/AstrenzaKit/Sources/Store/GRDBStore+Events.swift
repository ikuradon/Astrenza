import Foundation
import GRDB
import NostrCrypto
import NostrKit
import RelayCore
import StoreCore

extension GRDBStore: EventStore {
  /// Inserts the events in one transaction: all of them or, when a write fails, none (the error is thrown).
  public func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult {
    try database.write { try insert(events, from: relay, in: $0) }
  }

  public func known(matching filter: Filter) throws -> [Negentropy.Item] {
    let condition = try FilterSQL(filter)
    return try database.read { db in
      let rows = try Row.fetchCursor(
        db, sql: "SELECT created_at, id FROM event WHERE \(condition.whereClause)", arguments: condition.arguments)
      var known: [Negentropy.Item] = []
      while let row = try rows.next() {
        guard let id = EventID(hex: row["id"]) else { continue }
        known.append(Negentropy.Item(createdAt: row["created_at"], id: id))
      }
      return known
    }
  }

  public func noteSeen(_ ids: [EventID], on relay: RelayURL) throws {
    guard !ids.isEmpty else { return }
    try database.write { db in
      // One that went meanwhile would leave a note of nothing.
      let stored = try Self.storedIDs(ids, in: db)
      try Self.recordSeen(ids.filter(stored.contains), relay: relay, in: db)
    }
  }

  public func events(matching filter: Filter) throws -> [Event] {
    let query = try Self.query(filter, now: now())
    return try database.read { db in
      try Data.fetchAll(db, sql: query.sql, arguments: query.arguments).map(Self.decode)
    }
  }

  /// Walks the time index (`event_by_time`, the order `events(matching:)` lists) and keeps the matching events until
  /// the limit is reached, instead of collecting every event of the authors and sorting them (decision 0002, M2b-6b,
  /// measured in `HomeQueryTests`): about 4 ms with decoding for the home read of 300 authors and a week of history,
  /// against 20 ms to 120 ms. Its cost grows with the events newer than the page that the filter does not match, so it suits a feed
  /// whose authors write most of what the store holds.
  public func timelineEvents(matching filter: Filter) throws -> [Event] {
    let query = try Self.query(filter, index: "event_by_time", now: now())
    return try database.read { db in
      try Data.fetchAll(db, sql: query.sql, arguments: query.arguments).map(Self.decode)
    }
  }

  /// The SQL `events(matching:)` runs for a filter (the index test reads its plan).
  struct EventQuery {
    let sql: String
    let arguments: StatementArguments
  }

  /// `index`: an index the query must use (`INDEXED BY`), for the timeline read.
  static func query(_ filter: Filter, index: String? = nil, now: Int64 = clock()) throws -> EventQuery {
    var condition = try FilterSQL(filter)
    condition.add(notEnded(at: now))
    let source = index.map { "event INDEXED BY \($0)" } ?? "event"
    var sql = "SELECT raw_json FROM \(source) WHERE \(condition.whereClause) ORDER BY created_at DESC, id ASC"
    var arguments = condition.arguments
    if let limit = filter.limit {
      sql += " LIMIT ?"
      arguments += [limit]
    }
    return EventQuery(sql: sql, arguments: arguments)
  }

  /// Seeks the time index (`event_by_time`) at the cursor and walks it from there, whatever the depth (about 0.25 ms
  /// for a page of 100). Like the timeline read, its cost grows with the events the filter does not match that it
  /// walks past.
  public func timelinePage(
    matching filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event] {
    try page(
      Self.pageQuery(filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit, now: now()))
  }

  public func timelinePage(
    matching sent: SentFilter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event] {
    let sender = try sent.search.map { try Self.found(for: $0, by: sent.relays) } ?? Self.seen(on: sent.relays)
    return try page(
      Self.pageQuery(
        sent.filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit, sender: sender,
        fromFew: sent.search != nil, now: now()))
  }

  /// Without the end its writer gave it, or before it (NIP-40). In the SQL and not after it: a page that is not full is
  /// the last one.
  private static func notEnded(at now: Int64) -> KeysetSQL {
    KeysetSQL(
      condition:
        "NOT EXISTS (SELECT 1 FROM event_end WHERE event_end.event_seq = event.seq AND event_end.ends_at <= ?)",
      arguments: [now])
  }

  /// Sent by one of the relays.
  static func seen(on relays: Set<RelayURL>) -> KeysetSQL {
    let marks = databaseQuestionMarks(count: relays.count)
    return KeysetSQL(
      condition: """
        EXISTS (SELECT 1 FROM event_seen WHERE event_seen.event_id = event.id
        AND event_seen.relay IN (\(marks)))
        """, arguments: StatementArguments(relays.sorted().map(\.string)))
  }

  private func page(_ query: EventQuery) throws -> [Event] {
    try database.read { db in
      try Data.fetchAll(db, sql: query.sql, arguments: query.arguments).map(Self.decode)
    }
  }

  /// Counts on the author index (`event_by_author`, when the filter names its authors), between the plain time bounds
  /// of the range: on the time index a count walks every newer event of other authors (145 ms under 100,000 of them,
  /// against about 0.7 ms). `LIMIT` inside `COUNT` stops the walk at `cap` counted events.
  public func timelineCount(
    matching filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?,
    unreadRange: UnreadRange?, cap: Int
  ) throws -> Int {
    guard cap > 0 else { return 0 }
    let query = try Self.countQuery(
      filter, between: range, newerThan: marker, unreadRange: unreadRange, cap: cap, now: now())
    return try database.read { db in
      try Int.fetchOne(db, sql: query.sql, arguments: query.arguments) ?? 0
    }
  }

  /// The SQL of `timelinePage`: the filter, then the keyset condition beside a plain bound on `created_at` (the keyset
  /// condition alone scans the time index instead of seeking it), in the index's order (`created_at DESC, id ASC`)
  /// or, for `newer`, its reverse, so no page sorts. With a tag condition the tag index gives the rows instead
  /// (`NOT INDEXED` leaves only them, by their row id) and the page is sorted: the events that name one person are few,
  /// and on the time index every newer event of the store would be read to find them. `sender`: a condition on who sent
  /// it; `fromFew`: it is met by few events, which it lists by their row id.
  static func pageQuery(
    _ filter: Filter, from cursor: TimelineCursor?, direction: TimelineDirection, inclusive: Bool, limit: Int,
    sender: KeysetSQL? = nil, fromFew: Bool = false, now: Int64 = clock()
  ) throws -> EventQuery {
    var condition = try FilterSQL(filter)
    condition.add(notEnded(at: now))
    if let sender { condition.add(sender) }
    if let cursor { condition.add(KeysetSQL.beyond(cursor, direction, inclusive: inclusive)) }
    let order = direction == .older ? "created_at DESC, id ASC" : "created_at ASC, id DESC"
    let source = filter.tagValues.isEmpty && !fromFew ? "event INDEXED BY event_by_time" : "event NOT INDEXED"
    return EventQuery(
      sql: "SELECT raw_json FROM \(source) WHERE \(condition.whereClause) ORDER BY \(order) LIMIT ?",
      arguments: condition.arguments + [max(0, limit)])
  }

  /// The SQL of `timelineCount`. With both a marker and an unread range, the plain bound below their union stays
  /// outside the `OR`, so the index walk starts at it.
  static func countQuery(
    _ filter: Filter, between range: TimelineRange, newerThan marker: TimelineCursor?, unreadRange: UnreadRange?,
    cap: Int, now: Int64 = clock()
  ) throws -> EventQuery {
    var condition = try FilterSQL(filter)
    condition.add(notEnded(at: now))
    if let upper = range.upper { condition.add(KeysetSQL.beyond(upper, .older, inclusive: false)) }
    if let lower = range.lower { condition.add(KeysetSQL.beyond(lower, .newer, inclusive: false)) }
    switch (marker, unreadRange) {
    case (nil, nil): break
    case (let marker?, nil): condition.add(KeysetSQL.beyond(marker, .newer, inclusive: false))
    case (nil, let unread?): condition.add(KeysetSQL.inside(unread))
    case (let marker?, let unread?):
      let newer = KeysetSQL.beyond(marker, .newer, inclusive: false)
      let inside = KeysetSQL.inside(unread)
      condition.add(
        KeysetSQL(
          condition: "event.created_at >= ? AND ((\(newer.condition)) OR (\(inside.condition)))",
          arguments: [min(marker.createdAt, unread.lower.createdAt)] + newer.arguments + inside.arguments))
    }
    // A post counts as deleted only by its own author's request (NIP-09), as the home materializer applies it.
    let alive = """
      NOT EXISTS (SELECT 1 FROM deletion_target JOIN event AS deletion ON deletion.seq = deletion_target.event_seq
      WHERE deletion_target.target_id = event.id AND deletion.pubkey = event.pubkey)
      """
    let source = filter.authors == nil ? "event" : "event INDEXED BY event_by_author"
    return EventQuery(
      sql: "SELECT COUNT(*) FROM (SELECT 1 FROM \(source) WHERE \(condition.whereClause) AND \(alive) LIMIT ?)",
      arguments: condition.arguments + [cap])
  }

  /// Also one that has ended, for whoever still sees it: a list that shows it, a place that names it.
  public func event(id: EventID) throws -> Event? {
    try database.read { db in
      try Data.fetchOne(db, sql: "SELECT raw_json FROM event WHERE id = ?", arguments: [id.hex]).map(Self.decode)
    }
  }

  public func relays(seen id: EventID) throws -> Set<RelayURL> {
    try database.read { db in
      Set(
        try String.fetchAll(db, sql: "SELECT relay FROM event_seen WHERE event_id = ?", arguments: [id.hex]).map(
          RelayURL.init))
    }
  }

  /// The authors among `authors` of whom one of these relays, or anybody (nil), sent an event of these kinds, dated
  /// `since` or later.
  public func authors(
    among authors: [PublicKey], seenOn relays: [RelayURL]? = nil, kinds: [Int], since: Int64
  ) throws -> Set<PublicKey> {
    let marks = { (count: Int) in Array(repeating: "?", count: count).joined(separator: ",") }
    let isSeen = relays.map {
      """
       AND EXISTS (SELECT 1 FROM event_seen WHERE event_seen.event_id = event.id
        AND event_seen.relay IN (\(marks($0.count))))
      """
    }
    let sql = """
      SELECT author.value FROM json_each(?) AS author WHERE EXISTS (
        SELECT 1 FROM event INDEXED BY event_by_author
        WHERE event.pubkey = author.value AND event.kind IN (\(marks(kinds.count))) AND event.created_at >= ?\(isSeen ?? ""))
      """
    var arguments: StatementArguments = [Self.json(authors.map(\.hex))]
    arguments += StatementArguments(kinds)
    arguments += [since]
    arguments += StatementArguments((relays ?? []).map(\.string))
    let found = try database.read { db in try String.fetchAll(db, sql: sql, arguments: arguments) }
    return Set(found.compactMap(PublicKey.init(hex:)))
  }

  /// The insert inside a write transaction the caller holds. Same rules as `InMemoryStore`: the relay is recorded for
  /// every event (also duplicates and superseded ones), a stored id is a duplicate, and a replaceable or addressable
  /// event replaces the stored one of its key only when `ReplaceableKey.replaces` says so. What has ended (NIP-40) does
  /// not come in, and nothing of it is recorded.
  func insert(_ events: [VerifiedEvent], from relay: RelayURL?, in db: Database) throws -> InsertResult {
    var result = InsertResult()
    let now = now()
    for verified in events {
      let event = verified.event
      if event.hasEnded(at: now) {
        result.ended.append(event.id)
        continue
      }
      if let relay {
        try db.cachedStatement(sql: "INSERT OR IGNORE INTO event_seen (event_id, relay) VALUES (?, ?)")
          .execute(arguments: [event.id.hex, relay.string])
      }
      if try Bool.fetchOne(db, sql: "SELECT 1 FROM event WHERE id = ?", arguments: [event.id.hex]) == true {
        result.duplicates.append(event.id)
        continue
      }
      let replaceKey = ReplaceableKey(event).map(\.replaceKey)
      if let replaceKey {
        let row = try Row.fetchOne(
          db, sql: "SELECT seq, raw_json FROM event WHERE pubkey = ? AND kind = ? AND replace_key = ?",
          arguments: [event.pubkey.hex, event.kind, replaceKey])
        if let row {
          let stored = try Self.decode(row["raw_json"] as Data)
          guard ReplaceableKey.replaces(event, stored) else {
            result.superseded.append(event.id)
            continue
          }
          try db.execute(sql: "DELETE FROM event WHERE seq = ?", arguments: [row["seq"] as Int64])
          result.superseded.append(stored.id)
        }
      }
      try Self.store(event, replaceKey: replaceKey, in: db)
      result.inserted.append(event.id)
    }
    return result
  }

  private static func store(_ event: Event, replaceKey: String?, in db: Database) throws {
    try db.cachedStatement(
      sql: "INSERT INTO event (id, pubkey, kind, created_at, replace_key, raw_json) VALUES (?, ?, ?, ?, ?, ?)"
    ).execute(arguments: [event.id.hex, event.pubkey.hex, event.kind, event.createdAt, replaceKey, Data(event.rawJSON)])
    let seq = db.lastInsertedRowID
    let tagStatement = try db.cachedStatement(sql: "INSERT INTO event_tag (event_seq, name, value) VALUES (?, ?, ?)")
    for tag in event.tags {
      guard let name = tag.name, FilterSQL.isIndexedTagName(name), let value = tag.value else { continue }
      try tagStatement.execute(arguments: [seq, name, value])
    }
    if event.kind == 5 { try storeDeletionTargets(event, seq: seq, in: db) }
    if let end = event.endsAt {
      try db.cachedStatement(sql: "INSERT INTO event_end (event_seq, ends_at) VALUES (?, ?)")
        .execute(arguments: [seq, end])
    }
  }

  /// The targets of a deletion request (NIP-09): `e` tags with a valid event id, `a` tags with a valid coordinate.
  private static func storeDeletionTargets(_ event: Event, seq: Int64, in db: Database) throws {
    let statement = try db.cachedStatement(
      sql: "INSERT INTO deletion_target (event_seq, target_id, target_coordinate) VALUES (?, ?, ?)")
    for tag in event.tags {
      guard let value = tag.value else { continue }
      switch tag.name {
      case "e":
        if let id = EventID(hex: value) { try statement.execute(arguments: [seq, id.hex, nil as String?]) }
      case "a":
        if let coordinate = EventCoordinate(value) {
          try statement.execute(arguments: [seq, nil as String?, coordinate.description])
        }
      default: continue
      }
    }
  }

  static func decode(_ rawJSON: Data) throws -> Event {
    do {
      return try Event(json: rawJSON)
    } catch {
      throw GRDBStoreError.undecodable("event: \(error)")
    }
  }
}

extension ReplaceableKey {
  /// The `replace_key` column: empty for replaceable kinds, the `d` tag for addressable kinds.
  var replaceKey: String {
    switch self {
    case .replaceable: ""
    case .addressable(_, _, let identifier): identifier
    }
  }
}
