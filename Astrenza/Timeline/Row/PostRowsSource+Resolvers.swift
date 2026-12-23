import ResolverCore
import Resolvers
import TimelineSources

extension PostRowsSource {
  /// The screen's own resolvers (decision 0002, "Resolvers"): it tells them mobile data mode before the first row, which
  /// would otherwise download its pictures.
  func connect(_ resolvers: Resolvers?, mobileData: Bool) -> ResolversFeed? {
    guard let resolvers else { return nil }
    let feed = ResolversFeed(resolvers)
    feed.send(.mobileData(mobileData))
    resolverFeed = feed
    feed.results = Task { [weak self] in
      for await results in await resolvers.results() { self?.receive(resolved: results) }
    }
    return feed
  }
}
