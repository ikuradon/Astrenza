import AstrenzaCore
import Foundation
import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore

// Whom the timeline in Home's place reads and where (`SideSync`): somebody's follow list or a list of people, found as
// the account's own is (`Sync+Discovery`) and kept with the account's settings, or the relays a hashtag or a filter is
// read from.
extension Sync {
  /// What the machine reads now; `nil` while the person's follow list is not known.
  func sideRoutes() -> SyncRoutes? {
    guard let side else { return nil }
    guard var mask = side.mask else {
      guard let result = side.result else { return nil }
      // "My relays only" reads everybody there, wherever they write.
      let own = discoveryResult?.ownReadRelays ?? []
      let ownRelays = settings.mode == .ownRelays ? own : []
      let relays = settings.mode == .ownRelays ? Set(own) : Set(result.routes.values.flatMap(\.relays))
      return SyncRoutes(
        follows: result.follows, routes: result.routes, ownReadRelays: ownRelays,
        coverage: loadCoverage(relays.sorted(), kinds: SyncConfig().kinds))
    }
    let relays = Array(relays(of: side.subject).read.prefix(QueryPlanner.ownRelayLimit))
    let routes = mask.routes(relays)
    let coverage = mask.coverage(loadShapeCoverage(relays), relays: relays)
    self.side?.mask = mask
    return SyncRoutes(
      follows: routes.map(\.author), routes: Dictionary(uniqueKeysWithValues: routes.map { ($0.author, $0) }),
      ownReadRelays: [], coverage: coverage)
  }

  /// The relays a timeline that is not made of people is about: those it names, else the account's own read relays. With
  /// "My relays only" those of them that are the account's own are read, and no other. A search goes where the user sent
  /// it (`ReadRule`).
  func relays(of subject: TimelineSubject) -> (read: [RelayURL], notOwn: [RelayURL]) {
    let own = discoveryResult?.ownReadRelays ?? []
    guard case .filter(let filter) = subject, !filter.relays.isEmpty else { return (own, []) }
    if filter.posts.search != nil { return (filter.relays, []) }
    return (filter.relays.filter(readRule.allowsPosts), filter.relays.filter { !readRule.allowsPosts(on: $0) })
  }

  /// The account's own read relays, or the person's follows, are others now.
  func moveSide() async {
    guard side?.machine != nil, let routes = sideRoutes() else { return }
    await feedSide(.routesChanged(routes))
  }

  // MARK: - Somebody's follow list, or a list

  /// The list found last starts the timeline at once; it is asked for again unless that was a moment ago.
  func takeSnapshot(of subject: TimelineSubject) {
    let stored = try? store.discoverySnapshot(of: subject, account: account, bootstrap: settings.bootstrap)
    if case .success(let snapshot) = stored {
      let result = withPeopleOfStoredList(snapshot.result)
      if result.follows != snapshot.result.follows { sides.discovered[subject] = nil }
      side?.result = result
      side?.state.discovery.finishedAt = snapshot.finishedAt
      noteList()
    }
    askForPersonIfDue()
  }

  func askForPersonIfDue() {
    guard let subject = side?.subject, subject.owner != nil, discoveryPerson == nil else { return }
    if side?.result != nil, let last = sides.discovered[subject], now - last <= Self.discoveryRefreshInterval { return }
    side?.discoveryPending = true
  }

  /// The app came back, or the network path did: a list no relay had may be found now.
  func askForPersonAgain() {
    if side?.peopleUnsure == true, discoveryPerson == nil { side?.discoveryPending = true }
  }

  /// A discovery of the person finished. One cut short may lack lists that are there, so it replaces no earlier one,
  /// and neither does one that found no follows count as an answer, but for a list: that may name nobody. With no
  /// earlier one either is what there is to show for now; it is asked for again (`askForPersonAgain`), as the next pull
  /// does.
  func personFound(_ found: DiscoveryResult, cutShort: Bool) async {
    guard let subject = side?.subject, subject.owner == found.account else { return }
    // A list may have been changed since the discovery began, which then has not looked for all its people.
    let result = withPeopleOfStoredList(found)
    let old = side?.result
    let isFirst = old?.follows.isEmpty ?? true
    noteList()
    let isAnswer = !result.follows.isEmpty || side?.state.discovery.list != nil
    let isMissing = isFirst && !isAnswer && !storesFollowList(of: result.account)
    side?.state.discovery.missesFollowList = isMissing
    if isFirst || !cutShort && isAnswer { side?.peopleUnsure = isMissing || cutShort }
    guard old == nil || isAnswer && (isFirst || !cutShort) else { return }
    if !cutShort, isAnswer, result.follows == found.follows {
      sides.discovered[subject] = now
      do {
        try store.save(DiscoverySnapshot(result: result, finishedAt: unixNow), of: subject, account: account)
      } catch {
        note(.snapshotSaveFailed("\(error)"))
      }
    }
    side?.state.discovery.finishedAt = unixNow
    guard let old else {
      side?.result = result
      return await startSide()
    }
    await moveSide(from: old, to: result)
  }

  func moveSide(from old: DiscoveryResult, to result: DiscoveryResult) async {
    side?.result = result
    guard !old.readsLike(result) else { return }
    side?.state.discovery.changes += 1
    if Set(old.homeAuthors) != Set(result.homeAuthors) { side?.state.discovery.followsChanges += 1 }
    await moveSide()
  }

  /// What the newest version of the list says besides the people it shows.
  func noteList() {
    guard case .list(let address, _) = side?.subject else { return }
    side?.state.discovery.list = (try? storedList(address)).flatMap { $0 }.flatMap(PeopleList.init(event:)).map {
      DiscoveryState.List(isEmpty: $0.people.isEmpty, hasPrivatePart: $0.hasPrivatePart)
    }
  }

  private func storesFollowList(of person: PublicKey) -> Bool {
    if case .list = side?.subject { return false }
    return (try? store.events(matching: Filter(authors: [person], kinds: [3], limit: 1)).isEmpty == false) ?? false
  }
}

extension GRDBStore {
  /// `nil`: nobody has to be looked for first.
  private static func name(of subject: TimelineSubject) -> String? {
    switch subject {
    case .home(let person): "\(DiscoverySnapshot.storeName)-\(person.hex)"
    case .list(let address, _): "\(DiscoverySnapshot.storeName)-list-\(address)"
    case .hashtags, .filter: nil
    }
  }

  /// What the last discovery for `subject` found, for a timeline of `account`.
  func discoverySnapshot(
    of subject: TimelineSubject, account: PublicKey, bootstrap: [RelayURL]
  ) throws -> Result<DiscoverySnapshot, DiscoverySnapshot.Problem>? {
    guard let name = Self.name(of: subject), let owner = subject.owner,
      let data = try accountSettings(name: name, account: account)
    else { return nil }
    return DiscoverySnapshot.decode(data, account: owner, bootstrap: bootstrap).map { snapshot in
      var snapshot = snapshot
      if case .list = subject { snapshot.result.isList = true }
      return snapshot
    }
  }

  func save(_ snapshot: DiscoverySnapshot, of subject: TimelineSubject, account: PublicKey) throws {
    guard let name = Self.name(of: subject) else { return }
    try saveAccountSettings(try snapshot.encoded(), name: name, account: account)
  }

  /// No timeline shows this person's Home, or this list, any more.
  public func deleteDiscovery(of subject: TimelineSubject, account: PublicKey) throws {
    guard let name = Self.name(of: subject) else { return }
    try removeAccountSettings(name: name, account: account)
  }
}
