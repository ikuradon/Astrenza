import Foundation
import NostrKit
import RelayCore
import Store
import SyncCore

// The relays that do not open (`GoneRelays`), kept with the account from one start to the next.
extension Sync {
  private static let goneRelaysName = "gone-relays"

  private struct Stored: Codable {
    let relay: String
    let since: Int64
    let tried: Int64
    /// Not in what older versions kept.
    let days: Int?
    let counted: Int64?
  }

  /// None when what is stored cannot be read: they are found out again.
  func storedGoneRelays() -> GoneRelays {
    guard let data = try? store.accountSettings(name: Self.goneRelaysName, account: account),
      let stored = try? JSONDecoder().decode([Stored].self, from: data)
    else { return GoneRelays() }
    let failures = stored.compactMap { entry in
      RouteDiscovery.usableRelay(entry.relay).map { relay in
        let (since, tried, days, counted) = (entry.since, entry.tried, entry.days, entry.counted)
        return (relay, GoneRelays.Failure(since: since, tried: tried, days: days, counted: counted))
      }
    }
    return GoneRelays(failures: Dictionary(failures) { first, _ in first })
  }

  func save(_ relays: GoneRelays) {
    let stored = relays.failures.sorted { $0.key < $1.key }.map {
      Stored(
        relay: $0.key.string, since: $0.value.since, tried: $0.value.tried, days: $0.value.days,
        counted: $0.value.counted)
    }
    // One that could not be saved is found out again.
    guard let data = try? JSONEncoder().encode(stored) else { return }
    try? store.saveAccountSettings(data, name: Self.goneRelaysName, account: account)
  }
}
