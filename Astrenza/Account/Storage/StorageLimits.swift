import Foundation
import Resolvers
import SwiftUI

/// How much is kept, for all accounts (docs/spec.md, "Storage"). Kept as JSON in the user defaults: a store belongs to
/// one account.
struct StorageLimits: Hashable, Codable, Sendable {
  /// What the pictures may take, in bytes.
  var pictureBytes = 500_000_000
  /// Pictures not shown for this many days go; 0: they stay while there is room.
  var pictureDays = 30
  /// Posts older than this many days go; 0: they are kept for ever.
  var postDays = 0
  /// When a clean-up last ran to its end.
  var cleanedAt: Date?

  static let pictureSizes = [100_000_000, 500_000_000, 1_000_000_000, 2_000_000_000]
  static let pictureAges = [7, 30, 90, 0]
  static let postAges = [30, 90, 365, 0]

  static let key = "storageLimits"

  static func stored(in defaults: UserDefaults) -> StorageLimits {
    defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(StorageLimits.self, from: $0) } ?? StorageLimits()
  }

  func store(in defaults: UserDefaults) {
    guard let data = try? JSONEncoder().encode(self) else { return }
    defaults.set(data, forKey: Self.key)
  }

  var pictures: PictureLimits {
    PictureLimits(
      capacity: pictureBytes, maximumAge: pictureDays > 0 ? .seconds(Int64(pictureDays) * Self.day) : nil)
  }

  static let day: Int64 = 86_400

  /// Posts written before this second may go. `newest`: when the newest event stored was written. A clock that is set
  /// far ahead makes everything old, and what is stored says how late it is at least.
  static func before(days: Int, now: Date, newest: Int64?) -> Int64 {
    min(Int64(now.timeIntervalSince1970), newest ?? .max) - Int64(days) * day
  }

  /// A day after the last one.
  func isDue(now: Date) -> Bool {
    guard let cleanedAt else { return true }
    // A clock that was set back must not put it off for ever.
    return abs(now.timeIntervalSince(cleanedAt)) >= Double(Self.day)
  }
}
