import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore

/// What `Sync.followList` found.
public enum FollowListAnswer: Hashable, Sendable {
  /// The newest list the relays and this device know.
  case newest(Event)
  /// Every relay that would have it answered, and there is none.
  case none
  /// Too few relays answered to know. A list written now could wipe out what another app changed.
  case unknown
}

// A follow list is replaced as a whole, so the app changes only one it knows to be the newest (spec, "Writing").
extension Sync {
  /// How many of the account's write relays are asked, and how far ahead of this device's clock a list may be dated, in
  /// seconds.
  static let followListRelays = 5
  static let followListLead: Int64 = 365 * 24 * 3600

  /// The account's newest follow list (kind 3), for a change to it: asked now from the relays it writes to and from the
  /// index relays, which is where a changed list goes. Never from those the reading mode or the home plan would choose:
  /// their empty answers would say nothing about it. At least half of the write relays asked must answer; to say that
  /// there is none, every one of them and every index relay. It ends within the query layer's time limit.
  public func followList() async -> FollowListAnswer {
    let own = PublishPlanner.writeRelays(of: account, lists: storedLists(of: [account]))
    let asked = Array(own.prefix(Self.followListRelays))
    guard machine != nil, !stopped, !asked.isEmpty else { return .unknown }
    var spec = QuerySpec(
      authors: [account], kinds: [RelayLists.contactListKind], until: unixNow + Self.followListLead,
      recordsCoverage: false)
    spec.relays = asked + indexRelays.filter { !asked.contains($0) }
    var end: QueryEnd?
    for await case .ended(let value) in await query(spec, readsLocal: false) {
      end = value
      break
    }
    guard let silent = Self.silentRelays(end), asked.count(where: silent.contains) * 2 <= asked.count,
      asked.contains(where: { !silent.contains($0) }),
      let stored = try? store.events(matching: Filter(authors: [account], kinds: [RelayLists.contactListKind]))
    else { return .unknown }
    if let newest = RouteDiscovery.newest(stored, kind: RelayLists.contactListKind)[account] { return .newest(newest) }
    return silent.isEmpty && asked.count == own.count ? .none : .unknown
  }

  /// The relays that did not answer, or whose answer could not be stored; nil: nothing was asked.
  private static func silentRelays(_ end: QueryEnd?) -> Set<RelayURL>? {
    guard case .partial(let reasons) = end else { return end == nil ? nil : [] }
    var silent: Set<RelayURL> = []
    for reason in reasons {
      switch reason {
      case .stopped(let relay, _), .unstored(let relay): silent.insert(relay)
      case .mobileData: continue
      case .noRelay, .paused, .search: return nil
      }
    }
    return silent
  }

  /// The account changed its follow list: Home moves to it through a discovery in the background, which finds the routes
  /// of whoever is new. One that is running read the old list, so another follows it.
  func followListPublished() async {
    guard discoveryResult != nil else { return }
    backgroundDiscoveryPending = true
    await startPendingDiscovery()
  }
}
