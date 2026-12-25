import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Lists of people (docs/spec.md, "Lists"). One is replaced as a whole, like the follow list, so the app changes only one
// it knows to be the newest.
extension Sync {
  /// The newest version of a list of the account, for a change to it: asked now from the relays it writes to, at least
  /// half of which must answer, as for `newest(_:)` of a record. The index relays have no part in it: nobody looks for
  /// lists there, and this app sends them none. `none`: no relay that answered has it, or it was deleted.
  public func newest(_ list: EventCoordinate) async -> NewestRecord {
    let asked = listRelays(for: list.pubkey)
    guard !asked.isEmpty else { return .unknown(silent: []) }
    let spec = listSpec(kinds: [list.kind], identifier: list.identifier)
    guard let silent = await silentRelays(among: asked, for: spec) else { return .unknown(silent: []) }
    guard Self.isAnswered(by: asked, silent: silent), let lists = try? store.peopleLists(of: account) else {
      return .unknown(silent: silent)
    }
    return lists.first { $0.address == list }.map { .newest($0.event) } ?? .none
  }

  /// Asks the relays the account writes to for all its lists, which the store then has. The relays that said nothing;
  /// nil: none could be asked, or an answer could not be stored.
  public func refreshPeopleLists() async -> [RelayURL]? {
    let asked = listRelays(for: account)
    guard !asked.isEmpty else { return nil }
    return await silentRelays(among: asked, for: listSpec(kinds: PeopleList.kinds))
  }

  private func listRelays(for owner: PublicKey) -> [RelayURL] {
    guard owner == account, machine != nil, !stopped else { return [] }
    return Array(writeRelays().prefix(Self.recordRelays))
  }

  private func listSpec(kinds: [Int], identifier: String = "") -> QuerySpec {
    QuerySpec(
      authors: [account], kinds: kinds, tags: identifier.isEmpty ? [:] : ["d": [identifier]],
      until: unixNow + Self.recordLead, recordsCoverage: false)
  }

  /// The newest version this device holds.
  func storedList(_ address: EventCoordinate) throws -> Event? {
    try store.events(matching: Filter(authors: [address.pubkey], kinds: [address.kind]))
      .filter { PeopleList(event: $0)?.address == address }
      .max { ReplaceableKey.replaces($1, $0) }
  }

  /// The account changed a list, or discarded a change of one: the timeline on it moves to the people it names now.
  func listChanged(_ event: Event) async {
    guard let address = PeopleList(event: event)?.address, address == sideList?.address else { return }
    side?.discoveryPending = true
    await startPendingDiscovery()
  }

  var sideList: (address: EventCoordinate, hints: [RelayURL])? {
    if case .list(let address, let hints) = side?.subject { (address, hints) } else { nil }
  }
}
