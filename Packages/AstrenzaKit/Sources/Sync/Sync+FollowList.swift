import NostrKit
import SyncCore

/// What `Sync.followList` found.
public enum FollowListAnswer: Hashable, Sendable {
  /// The newest list the relays and this device know.
  case newest(Event)
  /// Every relay answered, and there is none.
  case none
  /// Too few relays answered to know. A list written now could wipe out what another app changed.
  case unknown
}

// A follow list is replaced as a whole, so the app changes only one it knows to be the newest (spec, "Writing").
extension Sync {
  /// The account's newest follow list (kind 3), asked from the relays it writes to now, for a change to it. At least half
  /// of the relays asked must answer; to say that there is none, all of them and a finished discovery, which asks the
  /// index relays too. It ends within the query layer's time limit.
  public func followList() async -> FollowListAnswer {
    guard let machine, !stopped else { return .unknown }
    let spec = QuerySpec(authors: [account], kinds: [RelayLists.contactListKind], recordsCoverage: false)
    let asked = machine.queryRelays(spec, lists: storedLists(of: [account])).count
    var end: QueryEnd?
    for await case .ended(let value) in await query(spec, readsLocal: false) {
      end = value
      break
    }
    let silent: Int
    switch end {
    case .complete: silent = 0
    case .partial(let reasons):
      let stopped = reasons.count { if case .stopped = $0 { true } else { false } }
      let others = reasons.contains { if case .stopped = $0 { false } else { $0 != .mobileData } }
      silent = others ? asked : stopped
    case nil: return .unknown
    }
    guard asked > 0, silent * 2 <= asked, silent < asked,
      let stored = try? store.events(matching: Filter(authors: [account], kinds: [RelayLists.contactListKind]))
    else { return .unknown }
    if let newest = RouteDiscovery.newest(stored, kind: RelayLists.contactListKind)[account] { return .newest(newest) }
    return silent == 0 && lastDiscoveryFinish != nil ? .none : .unknown
  }

  /// The account changed its follow list: Home moves to it through a discovery in the background, which finds the routes
  /// of whoever is new. One that is running read the old list, so another follows it.
  func followListPublished() async {
    guard discoveryResult != nil else { return }
    backgroundDiscoveryPending = true
    await startPendingDiscovery()
  }
}
