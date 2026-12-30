import AstrenzaCore
import NostrKit
import RelayCore

// A newer discovery result while the home sync runs.
extension SyncMachine {
  /// A newer discovery result: the follows, routes and own read relays it gives, the stored coverage of the relays it
  /// adds, and one replan. Before the start there is nothing to move: the shell starts with the newer result.
  mutating func routesChanged(_ new: SyncRoutes, _ output: inout [SyncCommand]) {
    guard account != nil else { return }
    follows = new.follows
    ownReadRelays = new.ownReadRelays
    routes = routesRead(new.routes)
    forgetUnnamedGone()
    for (relay, authors) in new.coverage.ranges.sorted(by: { $0.key < $1.key }) {
      let stored = !storedRelays.contains(relay)
      for (author, ranges) in authors {
        let shape = Filter(authors: [author], kinds: coverage.kinds).shape
        for range in ranges {
          let interval = CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound)
          coverage.record(interval)
          if stored { storedCoverage.record(interval) }
        }
      }
    }
    storedCoverage.takeCut(of: new.coverage)
    storedRelays.formUnion(Self.relays(new.routes, new.ownReadRelays, new.coverage))
    apply(replan(), &output)
  }

  /// The routes to plan and to judge gaps by, of those discovery found. "My relays only" reads everybody from the
  /// account's own read relays, wherever they write, so those alone say what is missing (docs/spec.md, "Relays and
  /// data").
  func routesRead(_ found: [PublicKey: AuthorRoute]) -> [PublicKey: AuthorRoute] {
    guard config.mode == .ownRelays else { return found }
    guard !ownReadRelays.isEmpty else { return [:] }
    var routes: [PublicKey: AuthorRoute] = [:]
    for author in follows + (config.readsAccount ? [account].compactMap(\.self) : []) {
      routes[author] = AuthorRoute(author: author, relays: ownReadRelays, source: .relayList)
    }
    return routes
  }

  /// The relays whose stored coverage a start or a newer discovery result carries: its routes, own read relays and
  /// the relays of its coverage.
  static func relays(
    _ routes: [PublicKey: AuthorRoute], _ ownReadRelays: [RelayURL], _ coverage: CoverageSnapshot
  ) -> Set<RelayURL> {
    Set(routes.values.flatMap(\.relays)).union(ownReadRelays).union(coverage.ranges.keys)
  }
}

/// What a newer discovery result gives the running home sync (`SyncInput.routesChanged`).
public struct SyncRoutes: Hashable, Sendable {
  public var follows: [PublicKey]
  public var routes: [PublicKey: AuthorRoute]
  public var ownReadRelays: [RelayURL]
  /// The stored coverage of the relays the sync did not read before: they resume from it, as at the start.
  public var coverage: CoverageSnapshot

  public init(
    follows: [PublicKey], routes: [PublicKey: AuthorRoute], ownReadRelays: [RelayURL], coverage: CoverageSnapshot
  ) {
    self.follows = follows
    self.routes = routes
    self.ownReadRelays = ownReadRelays
    self.coverage = coverage
  }
}
