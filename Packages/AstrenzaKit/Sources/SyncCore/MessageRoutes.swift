import NostrKit
import RelayCore

/// Where a person takes direct messages (NIP-17), pure: the relays of their newest kind 10050, in its order. Nowhere
/// else: a wrap says who it is for, and its writer promised that only these relays learn it.
public enum MessageRoutes {
  /// The most relays of one person that are used. NIP-17 asks for one to three; a longer list is somebody's mistake, or
  /// meant to make others write everywhere.
  public static let relayLimit = 5

  /// The usable relays of a kind 10050.
  public static func relays(in list: Event) -> [RelayURL] {
    let relays = RelayLists.messageRelays(in: list).compactMap(RouteDiscovery.usableRelay)
    return Array(RouteDiscovery.unique(relays.filter { !BootstrapRelays.isIndex($0) }).prefix(relayLimit))
  }

  /// The relays of the person's newest kind 10050 among `lists`; empty: they take no messages, as far as is known.
  public static func relays(of person: PublicKey, lists: [Event]) -> [RelayURL] {
    RouteDiscovery.newest(lists, kind: RelayLists.messageRelayKind)[person].map(relays(in:)) ?? []
  }
}
