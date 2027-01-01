import NostrKit
import RelayCore
import StoreCore

/// Which relays the account may ask, and for what (docs/spec.md, "Relays and data"). With "My relays only" they are its
/// own read relays, whatever would like to read. It judges the request itself and not who sends it, so nothing has to
/// remember to ask: the shell holds every session it opens and every request it sends to it (`Sync+Reads`).
public struct ReadRule: Hashable, Sendable {
  public let mode: ReadMode
  public let account: PublicKey
  /// The read relays of the account's newest relay list, without the index relays, and those still in use.
  public let readRelays: Set<RelayURL>
  public let writeRelays: Set<RelayURL>
  /// Where the account takes direct messages (kind 10050).
  public let messageRelays: Set<RelayURL>
  public let bootstrap: Set<RelayURL>

  /// `lists`: the account's stored kinds 3, 10002 and 10050. `inUse`: the read relays Home still reads, while it moves
  /// to those of a newer list.
  public init(
    mode: ReadMode, account: PublicKey, lists: [Event] = [], inUse: [RelayURL] = [], bootstrap: [RelayURL] = []
  ) {
    self.mode = mode
    self.account = account
    readRelays = Set(Self.readRelays(of: account, lists: lists) + inUse.filter { !BootstrapRelays.isIndex($0) })
    writeRelays = Set(PublishPlanner.writeRelays(of: account, lists: lists))
    messageRelays = Set(MessageRoutes.relays(of: account, lists: lists))
    self.bootstrap = Set(bootstrap)
  }

  /// The usable read relays of the account's newest relay list, without the index relays: they hold lists, not posts.
  public static func readRelays(of account: PublicKey, lists: [Event]) -> [RelayURL] {
    let list = RouteDiscovery.newest(lists, kind: RelayLists.relayListKind)[account]
    let entries = list.map(RelayLists.entries(relayList:)) ?? []
    return RouteDiscovery.unique(entries.filter(\.read).compactMap { RouteDiscovery.usableRelay($0.url) })
      .filter { !BootstrapRelays.isIndex($0) }
  }

  /// Posts may be read there.
  public func allowsPosts(on relay: RelayURL) -> Bool { mode == .outbox || readRelays.contains(relay) }

  /// The request may go to the relay.
  public func allows(_ filters: [Filter], on relay: RelayURL) -> Bool {
    if allowsPosts(on: relay) { return true }
    return !filters.isEmpty && filters.allSatisfy { isExempt($0, on: relay) }
  }

  /// What another relay is asked for all the same.
  private func isExempt(_ filter: Filter, on relay: RelayURL) -> Bool {
    // The user sent these words there.
    if filter.search != nil { return true }
    guard let kinds = filter.kinds, !kinds.isEmpty else { return false }
    // Whoever writes to the account leaves it there and nowhere else.
    if kinds == [MessageRoutes.wrapKind], filter.tagValues["p"] == [account.hex], messageRelays.contains(relay) {
      return true
    }
    guard filter.authors == [account] else { return false }
    // Lists of its own, which it and its other apps write there: a version it did not see would be missing here, and lost
    // once it writes a newer one.
    if writeRelays.contains(relay) { return isForOwnLists(kinds, filter) }
    guard bootstrap.contains(relay), kinds.allSatisfy(Self.isReplaceable) else { return false }
    // Its relay list also elsewhere: while it knows none, and when the relays of the one it knows are gone. Discovery
    // leaves these relays alone once a list is known.
    return BootstrapRelays.isIndex(relay) || kinds == [RelayLists.relayListKind]
  }

  /// The kinds of the account's lists that have a name of their own: its lists of people, and the sets of emoji
  /// (`EmojiLists.setKind`, which this target does not know).
  private static let namedLists = PeopleList.kinds + [30_030]

  /// Only lists, or that the account deleted some that the filter names by their address. Its posts are no list, nor is
  /// a word that one is deleted.
  private func isForOwnLists(_ kinds: [Int], _ filter: Filter) -> Bool {
    let names = filter.tagValues["a"] ?? []
    let namesLists =
      !names.isEmpty
      && names.allSatisfy { name in
        EventCoordinate(name).map { $0.pubkey == account && Self.namedLists.contains($0.kind) } ?? false
      }
    return kinds.allSatisfy { kind in
      Self.isReplaceable(kind) || Self.namedLists.contains(kind) || kind == 5 && namesLists
    }
  }

  private static func isReplaceable(_ kind: Int) -> Bool {
    kind == 0 || kind == RelayLists.contactListKind || (10_000..<20_000).contains(kind)
  }
}
