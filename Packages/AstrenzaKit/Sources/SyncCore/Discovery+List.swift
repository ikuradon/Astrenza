import NostrKit
import RelayCore

// The people a list names (docs/spec.md, "Timelines"), in place of those the account follows.
extension DiscoveryMachine {
  /// The relays the list's owner writes to, by the relay list just found, which were not asked for the list yet.
  mutating func askListOwnersRelays() -> [Command]? {
    guard list != nil, ownAsked == nil else { return nil }
    let written = PublishPlanner.writeRelays(of: account, lists: [relayLists[account]].compactMap(\.self))
    let next = written.prefix(Self.listOwnersRelays).filter { !listAsked.contains($0) }
    return next.isEmpty ? nil : fetchList(on: next)
  }

  /// So many of the relays a list's owner writes to are asked for it.
  static let listOwnersRelays = 5

  /// The list and its owner's relay list, only newer ones than those known.
  mutating func fetchList(on relays: [RelayURL]) -> [Command] {
    guard let list else { return [] }
    listAsked.formUnion(relays)
    let newer = Filter(
      authors: [account], kinds: [list.kind], tagValues: ["d": [list.identifier]],
      since: listEvent.map { Self.after($0.createdAt) }, limit: 1)
    let filters = filters([account], kinds: [RelayLists.relayListKind]) + [newer]
    return RouteDiscovery.unique(relays).map { submit(filters, to: $0) }
  }
}
