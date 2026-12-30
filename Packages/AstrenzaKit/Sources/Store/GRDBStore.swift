import Foundation
import GRDB

/// The store protocols on SQLite through GRDB (decision 0002, "Store"; decision 0004). macOS and iOS only (R2).
///
/// Every call is synchronous on the database's own serial queue, so the world loop can write inline (harness rules: no
/// database observation inside the loop). A copy of the value shares the same database.
public struct GRDBStore: Sendable {
  let database: DatabaseQueue
  /// The second it is, for what has an end (NIP-40).
  let now: @Sendable () -> Int64

  /// A store on a private in-memory database, for tests and the world loop.
  public init(now: @escaping @Sendable () -> Int64 = GRDBStore.clock) throws {
    try self.init(database: DatabaseQueue(), now: now)
  }

  /// A store on the database file at `path`, created when missing.
  public init(path: String) throws {
    try self.init(database: DatabaseQueue(path: path))
  }

  /// Runs the migrations the database has not seen yet.
  init(database: DatabaseQueue, now: @escaping @Sendable () -> Int64 = GRDBStore.clock) throws {
    try Self.givesRoomBack(database)
    try Schema.migrator.migrate(database)
    (self.database, self.now) = (database, now)
  }

  public static let clock: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) }

  /// Closes the database, once the call running on it has ended: its file may then be deleted. Every copy of the value
  /// throws from then on, and none makes the file again.
  public func close() throws { try database.close() }
}
