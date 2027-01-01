import Foundation
import GRDB
import RelayCore

/// The stretch of time the page "Data use" shows.
public enum DataUsePeriod: Hashable, Sendable {
  case today
  case month
}

/// What was counted in a period.
public struct DataUseReport: Sendable {
  public let counts: [DataUseKey: DataUseCount]
  /// The first day anything was counted of each source, whatever the period is.
  public let since: [DataUseSource: DataUseDay]
}

/// Keeps what a `DataUseMeter` counted: one row for each day, source and network, in a file of its own beside the
/// accounts', which share their connections and pictures (docs/spec.md, "Data use"). It is opened when it is first
/// written or read, never on the main thread.
public actor DataUseLog {
  /// How long a day is kept.
  static let months = 13

  public nonisolated let meter: DataUseMeter
  private let file: URL?
  private var opened: DatabaseQueue?

  /// `file`: nil keeps it in memory.
  public init(meter: DataUseMeter, file: URL?) {
    self.meter = meter
    self.file = file
  }

  /// Writes what was counted since the last time, to the day `now` is in, and drops the days that are too old. What
  /// cannot be written is counted with the next.
  public func write(at now: Date) throws {
    let counts = meter.take()
    guard !counts.isEmpty else { return }
    let day = DataUseDay(now)
    do {
      try database().write { db in
        for (key, count) in counts { try Self.add(count, to: key, on: day, in: db) }
        try db.execute(
          sql: "DELETE FROM data_use WHERE day < ?", arguments: [day.startOfMonth(before: Self.months).number])
      }
    } catch {
      meter.giveBack(counts)
      throw error
    }
  }

  /// What was counted, up to now.
  public func report(_ period: DataUsePeriod, at now: Date) throws -> DataUseReport {
    try write(at: now)
    let today = DataUseDay(now)
    let first = period == .today ? today : today.startOfMonth()
    return try database().read { db in
      var counts: [DataUseKey: DataUseCount] = [:]
      // Up to today: a phone whose clock was ahead has later days.
      let rows = try Row.fetchCursor(
        db, sql: "SELECT * FROM data_use WHERE day BETWEEN ? AND ?", arguments: [first.number, today.number])
      while let row = try rows.next() {
        guard let network = DataUseNetwork(rawValue: row["network"]) else { continue }
        counts[DataUseKey(DataUseSource(stored: row["source"]), network), default: DataUseCount()]
          .add(DataUseCount(row))
      }
      var since: [DataUseSource: DataUseDay] = [:]
      let days = try Row.fetchCursor(db, sql: "SELECT source, MIN(day) AS day FROM data_use GROUP BY source")
      while let row = try days.next() {
        since[DataUseSource(stored: row["source"])] = DataUseDay(number: row["day"])
      }
      return DataUseReport(counts: counts, since: since)
    }
  }

  /// Everything counted so far goes, with the file: one that cannot be read any more is made anew as well.
  public func reset() throws {
    _ = meter.take()
    try? opened?.close()
    opened = nil
    guard let file else { return }
    for suffix in ["", "-journal"] {
      let path = file.path(percentEncoded: false) + suffix
      if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
    }
  }

  // MARK: - The file

  func database() throws -> DatabaseQueue {
    if let opened { return opened }
    let database = try file.map(Self.open) ?? DatabaseQueue()
    try Self.migrator.migrate(database)
    opened = database
    return database
  }

  /// In a folder of its own that stays out of backups: what it says is about this device.
  private static func open(_ file: URL) throws -> DatabaseQueue {
    var folder = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    return try DatabaseQueue(path: file.path(percentEncoded: false))
  }

  private static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1") { db in
      try db.execute(
        sql: """
          CREATE TABLE data_use (
            day INTEGER NOT NULL,
            source TEXT NOT NULL,
            network INTEGER NOT NULL,
            down INTEGER NOT NULL,
            up INTEGER NOT NULL,
            events INTEGER NOT NULL,
            new_events INTEGER NOT NULL,
            connections INTEGER NOT NULL,
            failures INTEGER NOT NULL,
            purposes INTEGER NOT NULL,
            PRIMARY KEY (day, source, network)
          ) WITHOUT ROWID
          """)
    }
    migrator.registerMigration("v2", migrate: createMeasuredUse)
    return migrator
  }

  private static func add(
    _ count: DataUseCount, to key: DataUseKey, on day: DataUseDay, in db: Database
  ) throws {
    try db.execute(
      sql: """
        INSERT INTO data_use (day, source, network, down, up, events, new_events, connections, failures, purposes)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT DO UPDATE SET
          down = down + excluded.down, up = up + excluded.up, events = events + excluded.events,
          new_events = new_events + excluded.new_events, connections = connections + excluded.connections,
          failures = failures + excluded.failures, purposes = purposes | excluded.purposes
        """,
      arguments: [
        day.number, key.source.stored, key.network.rawValue, count.down, count.up, count.events, count.newEvents,
        count.connections, count.failures, count.purposes.rawValue,
      ])
  }
}

extension DataUseCount {
  fileprivate init(_ row: Row) {
    self.init()
    (down, up) = (row["down"], row["up"])
    (events, newEvents) = (row["events"], row["new_events"])
    (connections, failures) = (row["connections"], row["failures"])
    purposes = RelayPurposes(rawValue: row["purposes"])
  }
}

extension DataUseSource {
  /// A relay by its address, which none of the other words is.
  fileprivate var stored: String {
    switch self {
    case .relay(let relay): relay.string
    case .pictures: "pictures"
    case .videos: "videos"
    case .previewServer: "preview-server"
    case .pushServers: "push-servers"
    case .addresses: "addresses"
    }
  }

  fileprivate init(stored: String) {
    self =
      switch stored {
      case "pictures": .pictures
      case "videos": .videos
      case "preview-server": .previewServer
      case "push-servers": .pushServers
      case "addresses": .addresses
      default: .relay(RelayURL(stored))
      }
  }
}
