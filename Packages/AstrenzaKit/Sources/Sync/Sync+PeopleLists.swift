import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Lists of people (docs/spec.md, "Lists"). One is replaced as a whole, like the follow list, so the app changes only one
// it knows to be the newest.
extension Sync {
  /// The newest version of a list of the account, for a change to it: asked now from the relays it writes to, at least
  /// half of which must answer, and from its other relays, as for `newest(_:)` of a record. The index relays have no part
  /// in it: nobody looks for lists there, and this app sends them none. `none`: no relay that answered has it, or it was
  /// deleted.
  public func newest(_ list: EventCoordinate) async -> NewestRecord {
    let asked = listRelays(for: list.pubkey)
    guard !asked.isEmpty else { return .unknown(silent: []) }
    let spec = listSpec(kinds: [list.kind], identifier: list.identifier)
    guard let silent = await silentOwnRelays(among: [asked], for: spec)?.silent else { return .unknown(silent: []) }
    guard Self.isAnswered(by: asked, silent: silent), let lists = try? store.peopleLists(of: account) else {
      return .unknown(silent: silent)
    }
    return lists.first { $0.address == list }.map { .newest($0.event) } ?? .none
  }

  /// Asks the relays the account writes to or reads from for all its lists, which the store then has: on mobile data
  /// those that are connected, and always the ones that decide before a change. `came`: some of the lists are there, while
  /// other relays are still waited for. The relays of the account that said nothing or were left out, each of which may
  /// have another list; nil: none could be asked, or an answer could not be stored.
  public func refreshPeopleLists(_ came: @Sendable () async -> Void) async -> [RelayURL]? {
    let first = listRelays(for: account)
    let asked = first + ownListRelays().filter { !first.contains($0) }
    guard !asked.isEmpty else { return nil }
    let leftOut = QueryPlanner.everyOwnRelay(of: account, lists: storedLists(of: [account]))
      .filter { !asked.contains($0) }
    var spec = QuerySpec.ownLists(PeopleList.kinds, of: account, pages: 2)
    spec.relays = asked
    for await update in await query(spec, readsLocal: false) {
      switch update {
      case .stored: await came()
      case .ended(let end): return Self.silent(in: end)?.union(leftOut).sorted()
      case .local, .found, .answered: continue
      }
    }
    return nil
  }

  private func listRelays(for owner: PublicKey) -> [RelayURL] {
    guard owner == account, machine != nil, !stopped else { return [] }
    return Array(writeRelays().prefix(Self.recordRelays))
  }

  private func listSpec(kinds: [Int], identifier: String) -> QuerySpec {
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

  /// The account changed a list, or discarded a change of one: the timeline on it moves to the people it names now, or
  /// opens with them. Where those new on it write is looked up behind that, since one silent relay holds that up.
  func listChanged(_ event: Event) async {
    guard let address = PeopleList(event: event)?.address else { return }
    sides.discovered = sides.discovered.filter { if case .list(address, _) = $0.key { false } else { true } }
    guard address == sideList?.address else { return }
    side?.discoveryPending = true
    noteList()
    if let old = side?.result { await moveSide(from: old, to: withPeopleOfStoredList(old)) }
    await startPendingDiscovery()
  }

  /// `result` with the people the stored version of the open list names. Who is new on it is read where the store says
  /// they write, else on the bootstrap relays, until a look-up knows more.
  func withPeopleOfStoredList(_ result: DiscoveryResult) -> DiscoveryResult {
    guard let address = sideList?.address, let stored = try? storedList(address), let list = PeopleList(event: stored)
    else { return result }
    let people = Array(list.people.suffix(TimelineSubject.followLimit))
    guard people != result.follows else { return result }
    let known = known(of: people.filter { result.routes[$0] == nil }, [:])
    let routes = RouteDiscovery.routes(
      for: people, from: RouteInputs(relayLists: known, contactLists: known, bootstrap: settings.bootstrap))
    var result = result
    result.follows = people
    result.routes = routes.merging(result.routes.filter { routes[$0.key] != nil }) { $1 }
    return result
  }

  var sideList: (address: EventCoordinate, hints: [RelayURL])? {
    if case .list(let address, let hints) = side?.subject { (address, hints) } else { nil }
  }
}
