import NostrKit
import RelayCore

/// Where the words of a search go (docs/spec.md, "Search and hashtags"): to relays the account chose, else to those of
/// its own that say they search. The app names no relay of its own for it.
public struct SearchRelays: Hashable, Sendable {
  public enum Source: Hashable, Sendable {
    /// The account's search list (kind 10007).
    case list
    /// Entered on this device.
    case device
    /// Its read relays whose NIP-11 document says that they search (NIP-50).
    case readRelays
  }

  public let relays: [RelayURL]
  public let source: Source

  /// `nil`: no relay is known that searches. `list`: the account's newest stored kind 10007; `searching`: the relays
  /// that say they do. As many are asked as for one author's posts, fewer in mobile data mode.
  public init?(
    list: Event?, device: RelayURL?, readRelays: [RelayURL], searching: Set<RelayURL>, mobileData: Bool = false
  ) {
    let listed = (list.map(RelayLists.searchRelays) ?? []).compactMap(RouteDiscovery.usableRelay)
    let steps: [(Source, [RelayURL])] = [
      (.list, listed), (.device, device.map { [$0] } ?? []), (.readRelays, readRelays.filter(searching.contains)),
    ]
    guard let (source, relays) = steps.first(where: { !$0.1.isEmpty }) else { return nil }
    self.source = source
    let limit = mobileData ? QueryPlanner.mobileDataRelayLimit : QueryPlanner.relayLimit
    self.relays = Array(RouteDiscovery.unique(relays).prefix(limit))
  }
}
