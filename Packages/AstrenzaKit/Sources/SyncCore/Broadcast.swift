import NostrKit
import RelayCore

/// Sending a post on that is out already, as its author signed it, to relays the user picks (docs/spec.md, "How a post
/// went out").
public enum Broadcast {
  /// Relays for one tap at most.
  public static let relayLimit = 20

  /// Not a message, whoever wrote it: it is for its receiver alone. Not somebody else's post they marked as protected
  /// (NIP-70): only its author may hand it to a relay. Nor what no relay keeps.
  public static func allows(_ event: Event, by account: PublicKey) -> Bool {
    if messageKinds.contains(event.kind) || (20_000..<30_000).contains(event.kind) { return false }
    return event.pubkey == account || !event.tags.contains { $0.name == "-" }
  }

  /// NIP-04, NIP-59 and NIP-17.
  private static let messageKinds: Set = [4, 13, 14, 15, MessageRoutes.wrapKind]

  /// Those of the picked relays it goes to.
  public static func relays(_ picked: [RelayURL]) -> [RelayURL] {
    let usable = picked.compactMap { RouteDiscovery.usableRelay($0.string) }.filter { !BootstrapRelays.isIndex($0) }
    return Array(RouteDiscovery.unique(usable).prefix(relayLimit))
  }
}
