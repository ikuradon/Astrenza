import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Whom "My relays only" leaves out (docs/spec.md, "Relays and data"), for the settings and the diagnostics.
extension Sync {
  /// How far back a post counts, in seconds, and which kinds are posts.
  static let unseenReach: Int64 = 30 * 86_400
  private static let postKinds = [1, 6]
  /// The newest posts of everybody not found yet are asked for, so many pages at a time, and then again without those
  /// they brought: whoever writes most is gone after the first round. More rounds than this are not worth their data.
  private static let unseenPages = 10
  private static let unseenRounds = 20

  /// The follows of whom the account's read relays have nothing of the last 30 days, in either reading mode. Nil when that
  /// is not known: a relay did not answer, or was not asked on mobile data. What they send on the way is stored.
  public func unseenFollows() async -> [PublicKey]? {
    guard let result = discoveryResult, !result.ownReadRelays.isEmpty else { return nil }
    let since = unixNow - Self.unseenReach
    var missing = Set(result.follows).subtracting([account])
    for relay in result.ownReadRelays {
      for round in 0... {
        guard
          let found = try? store.authors(
            among: missing.sorted(), seenOn: result.ownReadRelays, kinds: Self.postKinds, since: since)
        else { return nil }
        let isStuck = round > 0 && found.isEmpty
        missing.subtract(found)
        if missing.isEmpty { return [] }
        guard !isStuck, round < Self.unseenRounds, !stopped, !state.mobileData else { return nil }
        if await holdsNoMore(of: missing.sorted(), since: since, on: relay) { break }
      }
    }
    guard
      let found = try? store.authors(
        among: missing.sorted(), seenOn: result.ownReadRelays, kinds: Self.postKinds, since: since)
    else { return nil }
    return result.follows.filter { missing.subtracting(found).contains($0) }
  }

  /// Asks the relay for the newest posts of these people; whether it sent all it has of them.
  private func holdsNoMore(of people: [PublicKey], since: Int64, on relay: RelayURL) async -> Bool {
    var spec = QuerySpec(
      authors: people, kinds: Self.postKinds, since: since, pages: Self.unseenPages, recordsCoverage: false)
    spec.relays = [relay]
    for await case .ended(let end) in await query(spec, readsLocal: false) { return end == .complete }
    return false
  }
}
