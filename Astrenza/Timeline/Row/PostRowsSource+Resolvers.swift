import ResolverCore
import Resolvers
import SwiftUI
import Sync
import TimelineSources

extension SyncState {
  /// What the network lets the lists load by themselves.
  var resolveNetwork: ResolveNetwork { ResolveNetwork(mobileData: mobileData, picturesWait: picturesWait) }
}

extension PostRowsSource {
  /// The screen's own resolvers (decision 0002, "Resolvers"): it tells them mobile data mode before the first row, which
  /// would otherwise download its pictures.
  func connect(_ resolvers: Resolvers?, network: ResolveNetwork) -> ResolversFeed? {
    guard let resolvers else { return nil }
    let feed = ResolversFeed(resolvers)
    feed.send(.network(network))
    resolverFeed = feed
    feed.results = Task { [weak self] in
      for await results in await resolvers.results() { self?.receive(resolved: results) }
    }
    return feed
  }

  /// A SwiftUI list does not say where a glide ends.
  func moving(in phase: ScrollPhase) {
    moving(phase != .idle, glides: phase == .decelerating || phase == .animating)
  }
}
