import Foundation
import GRDB
import RelayCore

/// What iOS itself measured of the app, over a day of its own that need not begin at midnight (docs/spec.md, "Data
/// use"). Nil: it did not say.
public struct MeasuredUse: Hashable, Sendable, Identifiable {
  public let began: Date
  public let ended: Date
  /// Seconds of processor time, and seconds the app was on the screen.
  public var processor: Double?
  public var onScreen: Double?
  /// Bytes in both directions together, whatever they were for.
  public var wifi: Int64?
  public var mobile: Int64?
  public var id: Date { ended }

  public init(began: Date, ended: Date) { (self.began, self.ended) = (began, ended) }
}

// Kept in the same file as the app's own count, and gone with it at a reset.
extension DataUseLog {
  static func createMeasuredUse(in db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE measured_use (
          ended INTEGER NOT NULL PRIMARY KEY,
          began INTEGER NOT NULL,
          processor REAL,
          on_screen REAL,
          wifi INTEGER,
          mobile INTEGER
        ) WITHOUT ROWID
        """)
  }

  /// Keeps what iOS told; the same day told again takes the first one's place.
  public func keep(_ use: MeasuredUse, at now: Date) throws {
    let oldest = DataUseDay(now).startOfMonth(before: Self.months).date() ?? .distantPast
    try database().write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO measured_use VALUES (?, ?, ?, ?, ?, ?)",
        arguments: [use.ended.second, use.began.second, use.processor, use.onScreen, use.wifi, use.mobile])
      try db.execute(sql: "DELETE FROM measured_use WHERE ended < ?", arguments: [oldest.second])
    }
  }

  /// Every day iOS told of, the newest first.
  public func measured() throws -> [MeasuredUse] {
    try database().read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM measured_use ORDER BY ended DESC").map { row in
        var use = MeasuredUse(began: Date(second: row["began"]), ended: Date(second: row["ended"]))
        (use.processor, use.onScreen) = (row["processor"], row["on_screen"])
        (use.wifi, use.mobile) = (row["wifi"], row["mobile"])
        return use
      }
    }
  }
}

extension Date {
  fileprivate var second: Int64 { Int64(timeIntervalSince1970.rounded()) }
  fileprivate init(second: Int64) { self.init(timeIntervalSince1970: TimeInterval(second)) }
}
