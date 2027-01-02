import Foundation
import GRDB
import NostrKit

// What a clean-up leaves whatever its age (docs/spec.md, "Storage"; decision 0002, "Cleaning up by age"). Two temporary
// tables tell it: `link`, what events name without a tag the store has in its index, and `held`, what stays under a
// policy for a reason of its own. What those and the newer posts show stays too, and what that shows (`mayGo`).
extension GRDBStore {
  /// The kinds whose rows and cards show what they name. An article's shows nothing of the kind.
  private static let showing =
    PostKinds.drawn.union(Repost.kinds).subtracting([PostKinds.article]).sorted().map(String.init)
    .joined(separator: ", ")
  /// The events one transaction reads for `link`, so that the timeline does not wait for all of them.
  static let linkSlice: Int64 = 2_000

  /// Brings `link` up to the newest event. A table of the store's own would need every event of every store read again
  /// for something asked once a day; this one is made anew by the first clean-up after a start of the app.
  func noteLinks() throws {
    while try database.write({ try Self.noteLinks(in: $0) }) { try Task.checkCancellation() }
  }

  /// Reads the next events for `link`. True: there are more.
  static func noteLinks(in db: Database) throws -> Bool {
    try db.execute(sql: linkTables)
    let looked = try Int64.fetchOne(db, sql: "SELECT seq FROM temp.looked_at") ?? 0
    let last = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM event") ?? 0
    guard looked < last else { return false }
    let end = min(last, looked + linkSlice)
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT seq, raw_json FROM event WHERE seq > ? AND seq <= ? AND (kind = 9735 OR (
          kind IN (\(showing)) AND CAST(raw_json AS TEXT) LIKE '%nostr:n%'
          AND (CAST(raw_json AS TEXT) LIKE '%nostr:note1%' OR CAST(raw_json AS TEXT) LIKE '%nostr:nevent1%'
            OR CAST(raw_json AS TEXT) LIKE '%nostr:naddr1%')))
        """, arguments: [looked, end])
    let insert = try db.cachedStatement(sql: "INSERT OR IGNORE INTO temp.link (value, source) VALUES (?, ?)")
    for row in rows {
      guard let event = try? decode(row["raw_json"]) else { continue }
      for value in untagged(event) { try insert.execute(arguments: [value, row["seq"] as Int64]) }
    }
    try db.execute(sql: "UPDATE temp.looked_at SET seq = ?", arguments: [end])
    return end < last
  }

  /// The notes and articles a post's text links to: its row draws the first as a card, with or without a `q` tag. And who paid for a
  /// zap: the receipt names them in a `P` tag only when the receiver's server likes to, in the request it holds always.
  private static func untagged(_ event: Event) -> [String] {
    guard event.kind == 9735 else { return NostrURI.posts(linkedIn: event.content).map(\.tagValue) }
    let requests = event.tags.filter { $0.name == "description" }.compactMap(\.value)
    return requests.compactMap { try? Event(json: $0) }.map(\.pubkey.hex)
  }

  /// SQLite gives the number of a deleted newest event to the next one: the trigger has that one read as well, and
  /// forgets what the one before it linked to, which the next would seem to show.
  private static let linkTables = """
    CREATE TEMP TABLE IF NOT EXISTS link (
      value TEXT NOT NULL,
      source INTEGER NOT NULL,
      PRIMARY KEY (value, source)
    ) WITHOUT ROWID;
    CREATE TEMP TABLE IF NOT EXISTS looked_at (id INTEGER PRIMARY KEY CHECK (id = 1), seq INTEGER NOT NULL);
    INSERT OR IGNORE INTO temp.looked_at (id, seq) VALUES (1, 0);
    CREATE TEMP TRIGGER IF NOT EXISTS look_again AFTER INSERT ON main.event
    WHEN NEW.seq <= (SELECT seq FROM looked_at) BEGIN
      UPDATE looked_at SET seq = NEW.seq - 1;
      DELETE FROM link WHERE source >= NEW.seq;
    END;
    """

  /// Fills `held` for a policy, in the transaction that asks `mayGo`.
  static func hold(_ policy: RetentionPolicy, in db: Database) throws {
    try db.execute(sql: "CREATE TEMP TABLE IF NOT EXISTS held (seq INTEGER PRIMARY KEY)")
    try db.execute(sql: "DELETE FROM temp.held")
    try db.execute(
      sql: "INSERT OR IGNORE INTO temp.held (seq) \(holding)",
      arguments: ["accounts": json(policy.accounts.map(\.hex)), "kept": json(policy.keptEvents.map(\.hex))])
  }

  /// The cross joins keep SQLite to this order: by itself it goes through every tag of the store to find a few.
  private static let holding = """
    SELECT event.seq FROM json_each(:kept) AS kept CROSS JOIN event ON event.id = kept.value
    UNION ALL
    -- What was said and done about those: a post's page shows the replies, and counts the reactions and the zaps.
    SELECT about.event_seq FROM json_each(:kept) AS kept
      CROSS JOIN event_tag AS about INDEXED BY event_tag_by_value ON about.name = 'e' AND about.value = kept.value
    UNION ALL
    SELECT event.seq FROM outbox CROSS JOIN event ON event.id = outbox.event_id
    UNION ALL
    SELECT event.seq FROM account_settings AS draft CROSS JOIN event ON event.id = substr(draft.name, -64)
      WHERE draft.name LIKE 'draft/reply/%' OR draft.name LIKE 'draft/quote/%'
    UNION ALL
    -- What names the accounts: replies, mentions, reactions, reposts and zaps, those they paid too.
    SELECT event_seq FROM event_tag WHERE name IN ('p', 'P') AND value IN (SELECT value FROM json_each(:accounts))
    UNION ALL
    SELECT source FROM temp.link WHERE value IN (SELECT value FROM json_each(:accounts))
    UNION ALL
    -- What the accounts' own events name: posts answered, reposted, quoted, reacted to, and those on their lists.
    SELECT named.seq FROM event AS own
      CROSS JOIN event_tag AS target INDEXED BY event_tag_by_event ON target.event_seq = own.seq
      CROSS JOIN event AS named ON named.id = target.value
      WHERE own.pubkey IN (SELECT value FROM json_each(:accounts)) AND target.name IN ('e', 'q')
    UNION ALL
    -- And the articles they name by address.
    SELECT named.seq FROM event AS own
      CROSS JOIN event_tag AS target INDEXED BY event_tag_by_event ON target.event_seq = own.seq
      CROSS JOIN event AS named ON named.kind = \(PostKinds.article) AND named.pubkey = substr(target.value, 7, 64)
        AND named.replace_key = substr(target.value, 72)
      WHERE own.pubkey IN (SELECT value FROM json_each(:accounts)) AND target.name IN ('a', 'q')
        AND target.value LIKE '\(PostKinds.article):%'
    UNION ALL
    -- What they zapped.
    SELECT named.seq FROM (
        SELECT event_seq AS seq FROM event_tag
          WHERE name = 'P' AND value IN (SELECT value FROM json_each(:accounts))
        UNION
        SELECT source FROM temp.link WHERE value IN (SELECT value FROM json_each(:accounts))) AS receipt
      CROSS JOIN event_tag AS target INDEXED BY event_tag_by_event ON target.event_seq = receipt.seq
      CROSS JOIN event AS named ON named.id = target.value
      WHERE target.name = 'e'
    UNION ALL
    -- What anybody pinned.
    SELECT named.seq FROM event AS pins
      CROSS JOIN event_tag AS target INDEXED BY event_tag_by_event ON target.event_seq = pins.seq
      CROSS JOIN event AS named ON named.id = target.value
      WHERE pins.kind = 10001 AND target.name = 'e'
    """

  /// How a tag names the article `shown`.
  private static let address = "shown.kind || ':' || shown.pubkey || ':' || shown.replace_key"

  /// The condition on `event` for what may go below `:cut`, once `hold` ran: the kinds of a policy, without what stays
  /// for itself, and without what a post that stays reposts, quotes or answers, since its row shows it. That goes on
  /// upwards: a new repost shows an old post and the one that quotes. So `above` climbs from an event to the posts that
  /// refer to it, and from those to the ones that refer to them, until one stays.
  static let mayGo = """
    event.created_at < :cut
    AND event.kind IN (\(RetentionPolicy.kinds.map(String.init).joined(separator: ", ")))
    AND event.pubkey NOT IN (SELECT value FROM json_each(:accounts))
    AND NOT EXISTS (SELECT 1 FROM temp.held WHERE held.seq = event.seq)
    AND NOT EXISTS (
      WITH RECURSIVE above(seq) AS (
        SELECT event.seq
        UNION
        SELECT later.seq FROM above
          CROSS JOIN event AS shown ON shown.seq = above.seq
          CROSS JOIN event_tag AS reference INDEXED BY event_tag_by_value
            ON reference.name IN ('e', 'q') AND reference.value = shown.id
          CROSS JOIN event AS later ON later.seq = reference.event_seq
          WHERE later.kind IN (\(showing))
        UNION
        SELECT later.seq FROM above
          CROSS JOIN event AS shown ON shown.seq = above.seq
          CROSS JOIN temp.link AS reference ON reference.value = shown.id
          CROSS JOIN event AS later ON later.seq = reference.source
          WHERE later.kind IN (\(showing))
        UNION
        SELECT later.seq FROM above
          CROSS JOIN event AS shown ON shown.seq = above.seq AND shown.kind = \(PostKinds.article)
          CROSS JOIN event_tag AS reference INDEXED BY event_tag_by_value
            ON reference.name IN ('a', 'q') AND reference.value = \(address)
          CROSS JOIN event AS later ON later.seq = reference.event_seq
          WHERE later.kind IN (\(showing))
        UNION
        SELECT later.seq FROM above
          CROSS JOIN event AS shown ON shown.seq = above.seq AND shown.kind = \(PostKinds.article)
          CROSS JOIN temp.link AS reference ON reference.value = \(address)
          CROSS JOIN event AS later ON later.seq = reference.source
          WHERE later.kind IN (\(showing))
      )
      SELECT 1 FROM above CROSS JOIN event AS later ON later.seq = above.seq
      WHERE later.created_at >= :cut
        OR later.pubkey IN (SELECT value FROM json_each(:accounts))
        OR EXISTS (SELECT 1 FROM temp.held WHERE held.seq = later.seq))
    """

  static func arguments(
    _ policy: RetentionPolicy, cut: Int64, _ others: [String: any DatabaseValueConvertible]
  ) -> StatementArguments {
    var values = others
    values["cut"] = cut
    values["accounts"] = json(policy.accounts.map(\.hex))
    return StatementArguments(values)
  }
}
