import GRDB
import NostrKit
import RelayCore
import StoreCore

/// What a clean-up may delete (docs/spec.md, "Storage"): posts, reposts, reactions and zap receipts written before
/// `before`, oldest first, a step at a time. It names what may go, not what stays: a profile, a list, a message, a
/// deletion or a kind nobody thought of here is never deleted for its age.
///
/// Whatever its age, everything stays from a day below the oldest reading place on, and besides (`GRDBStore.mayGo`):
/// what the accounts wrote, what is on its way, what a draft answers or quotes, what names the accounts, what they
/// answered, reposted, quoted, bookmarked, reacted to or zapped, what anybody pinned whose list is stored, and what a
/// post that stays shows in its row.
public struct RetentionPolicy: Hashable, Sendable {
  /// Nothing else is ever deleted for its age.
  public static let kinds = [1, 6, 7, 16, 9735]
  /// How far below a reading place everything stays: a list opens with a day below its place.
  public static let margin: Int64 = 86_400
  /// The most events one step deletes: about 100 ms of the store's queue on a Mac with 200,000 events, which every read
  /// waits for. Ids are random, so each event sits on index pages of its own and larger steps only wait longer.
  public static let stepLimit = 500

  /// Events with `created_at` below this second may go.
  public var before: Int64
  /// The accounts the store is of.
  public var accounts: Set<PublicKey>
  /// Events that stay for a reason the store does not know: an open screen shows them, or a draft with pictures and no
  /// text answers them.
  public var keptEvents: Set<EventID>
  /// The oldest second a list on screen reaches now: a reading place like the stored ones, since the reader can be there
  /// a moment later, among rows the list has and the store would not.
  public var shownDownTo: Int64?
  /// Where the step goes on: the second the one before deleted up to (`RetentionReport.through`), so that it does not
  /// look again at everything that stays.
  public var from: Int64
  public var limit: Int

  public init(
    before: Int64, accounts: Set<PublicKey>, keptEvents: Set<EventID> = [], shownDownTo: Int64? = nil,
    from: Int64 = .min, limit: Int = stepLimit
  ) {
    self.before = before
    self.accounts = accounts
    self.keptEvents = keptEvents
    self.shownDownTo = shownDownTo
    self.from = from
    self.limit = limit
  }
}

/// What one step of a clean-up did.
public struct RetentionReport: Hashable, Sendable {
  /// Deleted events, newest first.
  public var evicted: [EventID] = []
  /// The newest second an event was deleted from; nil: none was. Nothing stored claims that second or an older one any
  /// more, but for what stayed.
  public var through: Int64?
  /// Nothing is left to delete under the policy.
  public var isDone = true
  /// Coverage entries (account, relay, shape) whose intervals shrank.
  public var shrunkCoverage = 0
  /// Stored coverage shapes (their filter JSON) that did not decode. Their coverage was cut as if they matched every
  /// evicted event, since the pass cannot tell.
  public var undecodableShapes: [String] = []

  public init() {}
}

/// Where a policy stops in a store.
enum RetentionCut: Hashable {
  /// Events below this second may go.
  case at(Int64)
  /// A reading place names a post the store does not have, and nothing says when it was written: nothing may go.
  case unknownPlace
}

extension GRDBStore {
  /// One step of a clean-up, in one transaction, so that one broken off leaves whole steps behind. The coverage of
  /// what was deleted goes with it: it then starts after the newest deleted event, so no stretch is claimed that the
  /// store no longer holds. So does how far down a timeline of the user's went, where everybody's gaps start there:
  /// what was deleted is history, and no gap (`TimelineDepth`). The relay records go with the events; deletion requests
  /// stay, also when their targets go.
  public func evict(_ policy: RetentionPolicy) throws -> RetentionReport {
    try database.write { try Self.evict(policy, in: $0) }
  }

  /// `evict(_:)`, then `readBack` in the same transaction: it reads the coverage as the eviction left it, before any
  /// other write, and the eviction commits only with it (an error it throws rolls the eviction back).
  public func evict<Value>(
    _ policy: RetentionPolicy, readingBack readBack: (TransactionCoverage) throws -> Value
  ) throws -> (RetentionReport, Value) {
    try database.write { db in
      let report = try Self.evict(policy, in: db)
      return (report, try readBack(TransactionCoverage(db: db)))
    }
  }

  private static func evict(_ policy: RetentionPolicy, in db: Database) throws -> RetentionReport {
    var report = RetentionReport()
    guard case .at(let cut) = try cut(policy, in: db) else { return report }
    let going = try Row.fetchAll(
      db,
      sql: """
        SELECT event.seq, event.id, event.created_at FROM event INDEXED BY event_by_time
        WHERE event.created_at >= :from AND \(mayGo)
        ORDER BY event.created_at ASC, event.id DESC LIMIT :limit
        """, arguments: arguments(policy, cut: cut, ["from": policy.from, "limit": policy.limit]))
    guard let through = going.last.map({ $0["created_at"] as Int64 }) else { return report }
    report.evicted = try going.map { (time: $0["created_at"] as Int64, id: $0["id"] as String) }
      .sorted { $0.time == $1.time ? $0.id < $1.id : $0.time > $1.time }.map { try eventID($0.id) }
    report.through = through
    report.isDone = going.count < policy.limit
    try db.execute(sql: "DROP TABLE IF EXISTS temp.evicting")
    try db.execute(sql: "CREATE TEMP TABLE evicting (seq INTEGER PRIMARY KEY, id TEXT NOT NULL)")
    let statement = try db.cachedStatement(sql: "INSERT INTO temp.evicting (seq, id) VALUES (?, ?)")
    for row in going { try statement.execute(arguments: [row["seq"] as Int64, row["id"] as String]) }
    try shrinkCoverage(through: through, &report, in: db)
    try raiseDepths(to: through + 1, in: db)
    try db.execute(sql: "DELETE FROM event_seen WHERE event_id IN (SELECT id FROM temp.evicting)")
    try db.execute(sql: "DELETE FROM event WHERE seq IN (SELECT seq FROM temp.evicting)")
    try db.execute(sql: "DROP TABLE temp.evicting")
    return report
  }

  /// The policy's second, or a day below the oldest reading place of any timeline and account when that is earlier. A
  /// place whose post is gone is where its timeline's read marker is, as when the list opens.
  static func cut(_ policy: RetentionPolicy, in db: Database) throws -> RetentionCut {
    let unknown = try Bool.fetchOne(
      db,
      sql: """
        SELECT EXISTS (SELECT 1 FROM timeline_anchor AS place
          WHERE NOT EXISTS (SELECT 1 FROM event WHERE event.id = place.event_id)
            AND NOT EXISTS (
              SELECT 1 FROM read_marker AS marker
              WHERE marker.account = place.account AND marker.timeline = place.timeline))
        """)
    guard unknown == false else { return .unknownPlace }
    let stored = try Int64.fetchOne(
      db,
      sql: """
        SELECT MIN(time) FROM (
          SELECT created_at AS time FROM read_marker
          UNION ALL
          SELECT event.created_at FROM timeline_anchor AS place JOIN event ON event.id = place.event_id)
        """)
    guard let oldest = [stored, policy.shownDownTo].compactMap(\.self).min() else { return .at(policy.before) }
    return .at(min(policy.before, max(.min + RetentionPolicy.margin, oldest) - RetentionPolicy.margin))
  }

  /// The condition on `event` for what may go below `:cut`: the kinds of a policy, without what stays whatever its age.
  /// The cross joins keep SQLite to this order: by itself it goes through every tag of the store to find a few.
  static let mayGo = """
    event.created_at < :cut
    AND event.kind IN (\(RetentionPolicy.kinds.map(String.init).joined(separator: ", ")))
    AND event.pubkey NOT IN (SELECT value FROM json_each(:accounts))
    AND event.id NOT IN (SELECT value FROM json_each(:kept))
    AND event.id NOT IN (SELECT event_id FROM outbox)
    AND event.id NOT IN (
      SELECT substr(name, -64) FROM account_settings WHERE name LIKE 'draft/reply/%' OR name LIKE 'draft/quote/%')
    -- What names the accounts: replies, mentions, reactions, reposts and zaps, those they paid too.
    AND event.seq NOT IN (
      SELECT event_seq FROM event_tag
      WHERE name IN ('p', 'P') AND value IN (SELECT value FROM json_each(:accounts)))
    -- What the accounts' own events name: posts answered, reposted, quoted, reacted to, and those on their lists.
    AND event.id NOT IN (
      SELECT target.value FROM event AS own CROSS JOIN event_tag AS target INDEXED BY event_tag_by_event
        ON target.event_seq = own.seq
      WHERE own.pubkey IN (SELECT value FROM json_each(:accounts)) AND target.name IN ('e', 'q'))
    -- What they zapped.
    AND event.id NOT IN (
      SELECT target.value FROM event_tag AS payer
        CROSS JOIN event_tag AS target INDEXED BY event_tag_by_event ON target.event_seq = payer.event_seq
      WHERE payer.name = 'P' AND payer.value IN (SELECT value FROM json_each(:accounts)) AND target.name = 'e')
    -- What anybody pinned.
    AND event.id NOT IN (
      SELECT target.value FROM event AS pins CROSS JOIN event_tag AS target INDEXED BY event_tag_by_event
        ON target.event_seq = pins.seq
      WHERE pins.kind = 10001 AND target.name = 'e')
    -- What a post that stays reposts, quotes or answers: its row shows it.
    AND NOT EXISTS (
      SELECT 1 FROM event_tag AS reference INDEXED BY event_tag_by_value
        CROSS JOIN event AS later ON later.seq = reference.event_seq
      WHERE reference.name IN ('e', 'q') AND reference.value = event.id
        AND later.kind IN (1, 6, 16)
        AND (later.created_at >= :cut OR later.id IN (SELECT value FROM json_each(:kept))))
    """

  static func arguments(
    _ policy: RetentionPolicy, cut: Int64, _ others: [String: any DatabaseValueConvertible]
  ) -> StatementArguments {
    var values = others
    values["cut"] = cut
    values["accounts"] = json(policy.accounts.map(\.hex))
    values["kept"] = json(policy.keptEvents.map(\.hex))
    return StatementArguments(values)
  }

  /// Cuts the coverage of what goes, counting the entries that changed. A shape of people loses everything up to the
  /// newest deleted second, also when nothing of these people went: the coverage of one person lies in many shapes, each
  /// of other people together, and cut one by one they would leave a hole between two of them, which is a false gap. Any
  /// other shape is cut at the newest deleted event it matches. One that does not decode is reported and cut as if it
  /// matched everything: the pass cannot tell, and coverage must never claim an evicted event.
  private static func shrinkCoverage(through: Int64, _ report: inout RetentionReport, in db: Database) throws {
    var newestEvicted: [String: Int64?] = [:]
    let keys = try Row.fetchAll(
      db, sql: "SELECT DISTINCT account, relay, shape FROM coverage WHERE since <= ?", arguments: [through]
    ).map { row in CoverageKey(account: row["account"], relay: row["relay"], shape: row["shape"]) }
    for key in keys {
      let newest: Int64?
      if let cached = newestEvicted[key.shape] {
        newest = cached
      } else {
        let shape = try? shape(key.shape)
        if shape == nil { report.undecodableShapes.append(key.shape) }
        newest = try shape.map { try newestGone(of: $0, through: through, in: db) } ?? through
        newestEvicted[key.shape] = newest
      }
      guard let newest else { continue }
      let ranges = try Self.ranges(key, in: db)
      let kept = ranges.compactMap { range in
        range.upperBound <= newest ? nil : Swift.max(range.lowerBound, newest + 1)...range.upperBound
      }
      guard kept != ranges else { continue }
      try Self.replaceRanges(key, with: kept, in: db)
      report.shrunkCoverage += 1
    }
    report.undecodableShapes.sort()
  }

  /// The newest second the shape may not claim any more; nil: it lost nothing.
  private static func newestGone(of shape: FilterShape, through: Int64, in db: Database) throws -> Int64? {
    if let kinds = shape.kinds, Set(kinds).isDisjoint(with: RetentionPolicy.kinds) { return nil }
    if shape.authors != nil, shape.ids == nil, shape.tagValues.isEmpty { return through }
    guard let condition = try? FilterSQL(shape.filter) else { return through }
    return try Int64.fetchOne(
      db,
      sql: """
        SELECT MAX(event.created_at) FROM event
        WHERE event.seq IN (SELECT seq FROM temp.evicting) AND \(condition.whereClause)
        """, arguments: condition.arguments)
  }

  /// No timeline goes further down than the store now does.
  private static func raiseDepths(to second: Int64, in db: Database) throws {
    let rows = try Row.fetchAll(
      db, sql: "SELECT account, name, value FROM account_settings WHERE name LIKE ?",
      arguments: [TimelineDepth.settingsPrefix + "%"])
    for row in rows {
      guard let depth = TimelineDepth.second(row["value"]), depth < second else { continue }
      try db.execute(
        sql: "UPDATE account_settings SET value = ? WHERE account = ? AND name = ?",
        arguments: [TimelineDepth.value(second), row["account"] as String, row["name"] as String])
    }
  }
}
