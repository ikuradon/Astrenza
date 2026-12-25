import GRDB
import NostrKit
import StoreCore

/// How much room an account's store takes, and for what (docs/spec.md, "Storage"). The database is one file and SQLite
/// does not say which table takes how much of it, so the parts are shares: what the events take together, by the length
/// of each kind's events. They are near enough to say what is big, and always add up to the file.
public struct StoreSize: Hashable, Sendable {
  public enum Part: Hashable, Sendable, CaseIterable {
    /// The kinds a clean-up may delete (`RetentionPolicy.kinds`).
    case posts
    case profilesAndLists
    case messages
    case other

    init(kind: Int) {
      self =
        switch kind {
        case _ where RetentionPolicy.kinds.contains(kind): .posts
        case 0, 3, 10_000..<20_000, 30_000..<40_000: .profilesAndLists
        case 4, 1059: .messages
        default: .other
        }
    }
  }

  /// The file, in bytes.
  public let file: Int64
  /// Of the file: pages that hold nothing. The store fills them before the file grows (`GRDBStore.giveBack`).
  public let unused: Int64
  public let parts: [Part: Int64]
  /// The bytes of the file for each byte of an event.
  let perByte: Double

  /// `lengths`: of the events of each part; `tables`: what the other tables hold, which has no indexes to speak of.
  init(file: Int64, unused: Int64, lengths: [Part: Int64], tables: [Part: Int64]) {
    (self.file, self.unused) = (file, unused)
    let used = file - unused
    let events = max(0, used - tables.values.reduce(0, +))
    let length = lengths.values.reduce(0, +)
    let perByte = length > 0 ? Double(events) / Double(length) : 0
    var parts: [Part: Int64] = [:]
    for part in Part.allCases where part != .other {
      parts[part] = Int64(Double(lengths[part] ?? 0) * perByte) + (tables[part] ?? 0)
    }
    parts[.other] = max(0, used - parts.values.reduce(0, +))
    (self.parts, self.perByte) = (parts, perByte)
  }
}

/// What a clean-up would delete now.
public struct RetentionEstimate: Hashable, Sendable {
  public var count = 0
  /// About how much of the file they take.
  public var bytes: Int64 = 0
  /// A reading place holds posts the limit alone would delete: everything written since this second stays.
  public var heldSince: Int64?
  /// Nothing goes: a reading place names a post nobody knows the time of (`RetentionCut.unknownPlace`).
  public var isHeldWhole = false

  public init() {}
}

extension GRDBStore {
  /// The events one read looks at, so that the timeline does not wait for the whole count.
  static let countSlice: Int64 = 10_000

  /// Reads the size in many short reads. Throws `CancellationError` between two of them when the task was cancelled.
  public func size() throws -> StoreSize {
    var lengths: [StoreSize.Part: Int64] = [:]
    try eachSlice { slice in
      let rows = try database.read { db in
        try Row.fetchAll(
          db,
          sql: """
            SELECT kind, SUM(LENGTH(raw_json)) AS length FROM event NOT INDEXED WHERE seq BETWEEN ? AND ? GROUP BY kind
            """, arguments: [slice.lowerBound, slice.upperBound])
      }
      for row in rows { lengths[StoreSize.Part(kind: row["kind"]), default: 0] += row["length"] as Int64 }
    }
    return try database.read { db in
      let sealed = try Self.total(
        """
        SELECT (SELECT TOTAL(LENGTH(sealed)) FROM message) + (SELECT TOTAL(LENGTH(sealed)) FROM message_outgoing)
        """, in: db)
      let rest = try Self.total(
        """
        SELECT (SELECT TOTAL(LENGTH(shape) + LENGTH(relay) + 80) FROM coverage)
          + (SELECT TOTAL(LENGTH(shape) + LENGTH(relay) + 64) FROM filter_shape)
          + (SELECT TOTAL(LENGTH(value) + 80) FROM account_settings)
          + (SELECT TOTAL(LENGTH(raw_json) + LENGTH(relays) + 140) FROM outbox)
          + (SELECT TOTAL(LENGTH(relays) + 140) FROM delivery)
        """, in: db)
      let page = try Self.total("PRAGMA page_size", in: db)
      return StoreSize(
        file: page * (try Self.total("PRAGMA page_count", in: db)),
        unused: page * (try Self.total("PRAGMA freelist_count", in: db)), lengths: lengths,
        tables: [.messages: sealed, .other: rest])
    }
  }

  /// What `evict` would delete under the policy, step after step, counted by the same rules. `size`: the store's.
  public func estimate(_ policy: RetentionPolicy, size: StoreSize) throws -> RetentionEstimate {
    var estimate = RetentionEstimate()
    guard case .at(let cut) = try database.read({ try Self.cut(policy, in: $0) }) else {
      estimate.isHeldWhole = true
      return estimate
    }
    if cut < policy.before { estimate.heldSince = cut }
    try noteLinks()
    var length: Int64 = 0
    try eachSlice { slice in
      // A write for the temporary tables only.
      let row = try database.write { db in
        try Self.hold(policy, in: db)
        return try Row.fetchOne(
          db,
          sql: """
            SELECT COUNT(*) AS count, TOTAL(LENGTH(event.raw_json)) AS length FROM event NOT INDEXED
            WHERE event.seq BETWEEN :first AND :last AND \(Self.mayGo)
            """,
          arguments: Self.arguments(policy, cut: cut, ["first": slice.lowerBound, "last": slice.upperBound]))
      }
      estimate.count += row?["count"] ?? 0
      length += Int64(row?["length"] as Double? ?? 0)
    }
    estimate.bytes = Int64(Double(length) * size.perByte)
    return estimate
  }

  private func eachSlice(_ read: (ClosedRange<Int64>) throws -> Void) throws {
    let last = try database.read { try Int64.fetchOne($0, sql: "SELECT MAX(seq) FROM event") } ?? 0
    var first: Int64 = 1
    while first <= last {
      try Task.checkCancellation()
      try read(first...(first + Self.countSlice - 1))
      first += Self.countSlice
    }
  }

  private static func total(_ sql: String, in db: Database) throws -> Int64 {
    Int64(try Double.fetchOne(db, sql: sql) ?? 0)
  }
}

// MARK: - Giving room back

extension GRDBStore {
  /// The pages one step gives back: a few milliseconds, which every read waits for.
  static let vacuumStep = 500

  /// Before the first table: the empty pages of a new file can be given back in small steps. One made before keeps them
  /// for what comes, until `compact()`.
  static func givesRoomBack(_ database: DatabaseQueue) throws {
    try database.writeWithoutTransaction { try $0.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL") }
  }

  /// Gives empty pages at the end of a clean-up back to the device, a step at a time. True when a next step has more to
  /// give; a file made before the store could do this gives nothing.
  public func giveBack() throws -> Bool {
    try database.write { db in
      guard try Int.fetchOne(db, sql: "PRAGMA auto_vacuum") == 2 else { return false }
      try db.execute(sql: "PRAGMA incremental_vacuum(\(Self.vacuumStep))")
      return try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0 > 0
    }
  }

  /// Writes the whole file anew without its empty pages; from then on `giveBack()` works on it too. Everything that
  /// reads the store waits meanwhile, and the device needs room for a copy of what is used and for the old file
  /// (`roomToCompact`).
  public func compact() throws { try database.vacuum() }
}

extension StoreSize {
  /// The free room `GRDBStore.compact()` needs at most.
  public var roomToCompact: Int64 { file + (file - unused) }
}
