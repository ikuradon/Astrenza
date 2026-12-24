import AstrenzaCore
import Foundation
import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore

// Whom the timeline in Home's place reads and where (`SideSync`): somebody's follow list, found as the account's own is
// (`Sync+Discovery`) and kept with the account's settings, or the account's read relays for a hashtag.
extension Sync {
  /// What the machine reads now; `nil` while the person's follow list is not known.
  func sideRoutes() -> SyncRoutes? {
    guard let side else { return nil }
    let own = discoveryResult?.ownReadRelays ?? []
    guard var mask = side.mask else {
      guard let result = side.result else { return nil }
      // "My relays only" reads everybody there, wherever they write.
      let ownRelays = settings.mode == .ownRelays ? own : []
      let relays = settings.mode == .ownRelays ? Set(own) : Set(result.routes.values.flatMap(\.relays))
      return SyncRoutes(
        follows: result.follows, routes: result.routes, ownReadRelays: ownRelays,
        coverage: loadCoverage(relays.sorted(), kinds: SyncConfig().kinds))
    }
    let relays = Array(own.prefix(QueryPlanner.ownRelayLimit))
    let routes = mask.routes(relays)
    let coverage = mask.coverage(loadShapeCoverage(relays), relays: relays)
    self.side?.mask = mask
    return SyncRoutes(
      follows: routes.map(\.author), routes: Dictionary(uniqueKeysWithValues: routes.map { ($0.author, $0) }),
      ownReadRelays: [], coverage: coverage)
  }

  /// The account's own read relays, or the person's follows, are others now.
  func moveSide() async {
    guard side?.machine != nil, let routes = sideRoutes() else { return }
    await feedSide(.routesChanged(routes))
  }

  // MARK: - Somebody's follow list

  /// The list found last starts the timeline at once; it is asked for again unless that was a moment ago.
  func takeSnapshot(of person: PublicKey) {
    let stored = try? store.discoverySnapshot(of: person, account: account, bootstrap: settings.bootstrap)
    if case .success(let snapshot) = stored {
      side?.result = snapshot.result
      side?.state.discovery.finishedAt = snapshot.finishedAt
    }
    askForPersonIfDue()
  }

  func askForPersonIfDue() {
    guard let person = sidePerson, discoveryPerson == nil else { return }
    if side?.result != nil, let last = sides.discovered[person], now - last <= Self.discoveryRefreshInterval { return }
    side?.discoveryPending = true
  }

  /// The app came back, or the network path did: a list no relay had may be found now.
  func askForPersonAgain() {
    if side?.peopleUnsure == true, discoveryPerson == nil { side?.discoveryPending = true }
  }

  /// A discovery of the person finished. One cut short may lack lists that are there, so it replaces no earlier one,
  /// and neither does one that found no follows count as an answer. With no earlier one either is what there is to
  /// show for now; it is asked for again (`askForPersonAgain`), as the next pull does.
  func personFound(_ result: DiscoveryResult, cutShort: Bool) async {
    guard sidePerson == result.account else { return }
    let old = side?.result
    let isFirst = old?.follows.isEmpty ?? true
    let isMissing = isFirst && result.follows.isEmpty && !storesFollowList(of: result.account)
    side?.state.discovery.missesFollowList = isMissing
    if isFirst || !cutShort && !result.follows.isEmpty { side?.peopleUnsure = isMissing || cutShort }
    guard old == nil || !result.follows.isEmpty && (isFirst || !cutShort) else { return }
    if !cutShort, !result.follows.isEmpty {
      sides.discovered[result.account] = now
      do {
        try store.save(
          DiscoverySnapshot(result: result, finishedAt: unixNow), of: result.account, account: account)
      } catch {
        note(.snapshotSaveFailed("\(error)"))
      }
    }
    side?.result = result
    side?.state.discovery.finishedAt = unixNow
    guard let old else { return await startSide() }
    guard !old.readsLike(result) else { return }
    side?.state.discovery.changes += 1
    if Set(old.homeAuthors) != Set(result.homeAuthors) { side?.state.discovery.followsChanges += 1 }
    await moveSide()
  }

  private func storesFollowList(of person: PublicKey) -> Bool {
    (try? store.events(matching: Filter(authors: [person], kinds: [3], limit: 1)).isEmpty == false) ?? false
  }
}

extension GRDBStore {
  private static func name(of person: PublicKey) -> String { "\(DiscoverySnapshot.storeName)-\(person.hex)" }

  /// What the last discovery of `person` found, for a timeline of `account`.
  func discoverySnapshot(
    of person: PublicKey, account: PublicKey, bootstrap: [RelayURL]
  ) throws -> Result<DiscoverySnapshot, DiscoverySnapshot.Problem>? {
    guard let data = try accountSettings(name: Self.name(of: person), account: account) else { return nil }
    return DiscoverySnapshot.decode(data, account: person, bootstrap: bootstrap)
  }

  func save(_ snapshot: DiscoverySnapshot, of person: PublicKey, account: PublicKey) throws {
    try saveAccountSettings(try snapshot.encoded(), name: Self.name(of: person), account: account)
  }

  /// No timeline shows this person's Home any more.
  public func deleteDiscovery(of person: PublicKey, account: PublicKey) throws {
    try removeAccountSettings(name: Self.name(of: person), account: account)
  }
}
