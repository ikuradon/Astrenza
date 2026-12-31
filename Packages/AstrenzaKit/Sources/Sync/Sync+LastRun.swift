import Foundation
import SyncCore

// Since when Home reads, kept with the account while it does: the next run of the app knows by it that this one was ended
// in the middle.
extension Sync {
  private static let readSinceName = "read-since"

  func storedReadSince() -> Int64? {
    guard let data = try? store.accountSettings(name: Self.readSinceName, account: account) else { return nil }
    return try? JSONDecoder().decode(Int64?.self, from: data)
  }

  /// When it cannot be saved the marker of the next start stands at its gap's own beginning.
  func save(readSince: Int64?) {
    guard let data = try? JSONEncoder().encode(readSince) else { return }
    try? store.saveAccountSettings(data, name: Self.readSinceName, account: account)
  }
}
