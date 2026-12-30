import GRDB

/// The database schema as versioned GRDB migrations (decision 0002, "Store"; plan 5.3). A migration is never edited
/// once released: a change is a new migration.
enum Schema {
  static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1", migrate: v1)
    migrator.registerMigration("v2", migrate: v2)
    migrator.registerMigration("v3", migrate: v3)
    migrator.registerMigration("v4", migrate: v4)
    migrator.registerMigration("v5", migrate: v5)
    migrator.registerMigration("v6", migrate: v6)
    migrator.registerMigration("v7", migrate: v7)
    return migrator
  }

  /// Table names, for the migration test.
  static let tables = [
    "event", "event_tag", "event_seen", "deletion_target", "filter_shape", "coverage", "read_marker",
    "timeline_anchor", "learned_limit", "account_settings", "outbox", "message", "message_outgoing",
    "delivery", "search", "search_found", "event_end",
  ]

  /// Internal for the rollback test, which opens a v2 store with a migrator that knows only v1 (an older build).
  static func v1(_ db: Database) throws {
    try db.execute(sql: events)
    try db.execute(sql: perAccount)
    try db.execute(sql: perRelay)
  }

  /// Events, shared across accounts. `raw_json` holds the bytes exactly as received. `replace_key` is the empty string
  /// for replaceable kinds (0, 3, 10000-19999), the `d` tag for addressable kinds (30000-39999) and NULL otherwise; the
  /// unique index keeps one event per key (the newest, chosen on insert). `event_tag` indexes the first value of every
  /// tag with a single-letter name, the tags NIP-01 filters can ask for (`#e`, `#p`, `#d`, `#a`, `#t`, ...).
  private static let events = """
    CREATE TABLE event (
      seq INTEGER PRIMARY KEY,
      id TEXT NOT NULL UNIQUE,
      pubkey TEXT NOT NULL,
      kind INTEGER NOT NULL,
      created_at INTEGER NOT NULL,
      replace_key TEXT,
      raw_json BLOB NOT NULL
    );
    CREATE INDEX event_by_time ON event(created_at DESC, id);
    CREATE INDEX event_by_author ON event(pubkey, kind, created_at DESC);
    CREATE INDEX event_by_kind ON event(kind, created_at DESC);
    CREATE UNIQUE INDEX event_by_replace_key ON event(pubkey, kind, replace_key) WHERE replace_key IS NOT NULL;

    CREATE TABLE event_tag (
      event_seq INTEGER NOT NULL REFERENCES event(seq) ON DELETE CASCADE,
      name TEXT NOT NULL,
      value TEXT NOT NULL
    );
    CREATE INDEX event_tag_by_value ON event_tag(name, value, event_seq);
    CREATE INDEX event_tag_by_event ON event_tag(event_seq);

    -- Which relay sent an event. Kept for events not stored (a superseded replaceable event) and removed with an
    -- evicted one.
    CREATE TABLE event_seen (
      event_id TEXT NOT NULL,
      relay TEXT NOT NULL,
      PRIMARY KEY (event_id, relay)
    ) WITHOUT ROWID;

    -- The targets of deletion requests (kind 5, NIP-09): event ids from `e` tags and coordinates from `a` tags. The
    -- request itself (author, time) is its event row; kind 5 events are never evicted.
    CREATE TABLE deletion_target (
      event_seq INTEGER NOT NULL REFERENCES event(seq) ON DELETE CASCADE,
      target_id TEXT,
      target_coordinate TEXT,
      CHECK ((target_id IS NULL) != (target_coordinate IS NULL))
    );
    CREATE INDEX deletion_by_id ON deletion_target(target_id) WHERE target_id IS NOT NULL;
    CREATE INDEX deletion_by_coordinate ON deletion_target(target_coordinate) WHERE target_coordinate IS NOT NULL;
    CREATE INDEX deletion_by_event ON deletion_target(event_seq);
    """

  /// Per account (decision 0002, "Coverage per author"): filter shapes sent and completed intervals per relay and shape
  /// (`shape` is the shape's filter JSON), the read marker and the anchor per timeline.
  private static let perAccount = """
    CREATE TABLE filter_shape (
      account TEXT NOT NULL,
      relay TEXT NOT NULL,
      shape TEXT NOT NULL,
      PRIMARY KEY (account, relay, shape)
    ) WITHOUT ROWID;

    CREATE TABLE coverage (
      account TEXT NOT NULL,
      relay TEXT NOT NULL,
      shape TEXT NOT NULL,
      since INTEGER NOT NULL,
      until INTEGER NOT NULL,
      CHECK (since <= until),
      PRIMARY KEY (account, relay, shape, since)
    ) WITHOUT ROWID;

    CREATE TABLE read_marker (
      account TEXT NOT NULL,
      timeline TEXT NOT NULL,
      event_id TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (account, timeline)
    ) WITHOUT ROWID;

    CREATE TABLE timeline_anchor (
      account TEXT NOT NULL,
      timeline TEXT NOT NULL,
      event_id TEXT NOT NULL,
      offset_points REAL NOT NULL,
      PRIMARY KEY (account, timeline)
    ) WITHOUT ROWID;
    """

  /// v2 (M2b-5b) adds one table and touches nothing that exists (decision 0004: not a data migration). Settings per
  /// account and settings group (`name`, for example "sync"), outside the event tables: `value` is the group's JSON,
  /// which its owner decodes with defaults for missing fields, so a new setting needs no schema change.
  private static func v2(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE account_settings (
          account TEXT NOT NULL,
          name TEXT NOT NULL,
          value BLOB NOT NULL,
          PRIMARY KEY (account, name)
        ) WITHOUT ROWID;
        """)
  }

  /// v3 adds the outbox and touches nothing that exists (decision 0004: not a data migration): the events the accounts
  /// on this device wrote that are still on their way. `raw_json` holds the signed event as it is sent, also when a
  /// newer event replaced it in the event table; `created_at` is when it was written or tried again; `planned` is 0
  /// while the relays of the people it is for are to be looked up; `relays` is a JSON list with each relay's state.
  private static func v3(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE outbox (
          event_id TEXT NOT NULL PRIMARY KEY,
          account TEXT NOT NULL,
          raw_json BLOB NOT NULL,
          created_at INTEGER NOT NULL,
          planned INTEGER NOT NULL,
          relays BLOB NOT NULL
        );
        """)
  }

  /// v4 adds what direct messages need and touches nothing that exists (decision 0004: not a data migration). `message`
  /// says what came of each event that may hold one: `sealed` is the message under a key of this device (decision 0006),
  /// `problem` why there is none, in one word that tells nothing of it. Who wrote and when is in `sealed` too. A row
  /// goes with its event, and one that is missing is made again from it. `message_outgoing` is what the account wrote
  /// until its own copy came back, sealed the same way: that exists nowhere else.
  private static func v4(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE message (
          event_id TEXT NOT NULL PRIMARY KEY REFERENCES event(id) ON DELETE CASCADE,
          problem TEXT,
          sealed BLOB,
          CHECK ((problem IS NULL) != (sealed IS NULL))
        );
        CREATE TABLE message_outgoing (
          id TEXT NOT NULL PRIMARY KEY,
          sealed BLOB NOT NULL
        );
        """)
  }

  /// v5 adds what came of the posts that were sent, and sending a post on that is out already (decision 0004: not a data
  /// migration). `delivery` has one row per event the outbox is done with, `relays` as in the outbox; it keeps the newest
  /// `Delivery.limit`. `broadcast` is 1 for an entry that is lost to nobody when no relay takes it.
  private static func v5(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE delivery (
          event_id TEXT NOT NULL PRIMARY KEY,
          account TEXT NOT NULL,
          ended_at INTEGER NOT NULL,
          relays BLOB NOT NULL
        );
        ALTER TABLE outbox ADD COLUMN broadcast INTEGER NOT NULL DEFAULT 0;
        """)
  }

  /// v6 adds what relays found for the searches of the user's timelines (decision 0004: not a data migration). `search` has
  /// a row for each relay a timeline asks, `shape` as in `coverage`; without the row nothing is noted or claimed for that
  /// search. A row of `search_found` goes with its event and with its search.
  private static func v6(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE search (
          id INTEGER PRIMARY KEY,
          account TEXT NOT NULL,
          relay TEXT NOT NULL,
          shape TEXT NOT NULL,
          UNIQUE (account, shape, relay)
        );
        CREATE TABLE search_found (
          search_id INTEGER NOT NULL REFERENCES search(id) ON DELETE CASCADE,
          event_seq INTEGER NOT NULL REFERENCES event(seq) ON DELETE CASCADE,
          PRIMARY KEY (search_id, event_seq)
        ) WITHOUT ROWID;
        CREATE INDEX search_found_by_event ON search_found(event_seq);
        """)
  }

  /// v7 adds the ends some writers give their posts (NIP-40, `Event.endsAt`), one row for each that has one (decision
  /// 0004: not a data migration, so what was stored before has none). A row goes with its event.
  private static func v7(_ db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE event_end (
          event_seq INTEGER PRIMARY KEY REFERENCES event(seq) ON DELETE CASCADE,
          ends_at INTEGER NOT NULL
        );
        """)
  }

  /// Limits learned from a relay's refusals (`LearnedLimits`), one row per entry. `learned_at` is wall-clock Unix
  /// seconds (decision 0002, M2b-3 note): the monotonic clock does not survive a relaunch.
  private static let perRelay = """
    CREATE TABLE learned_limit (
      relay TEXT NOT NULL,
      entry TEXT NOT NULL,
      value INTEGER NOT NULL,
      learned_at INTEGER,
      PRIMARY KEY (relay, entry)
    ) WITHOUT ROWID;
    """
}
