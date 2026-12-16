import Foundation
import ResolverCore
import Resolvers
import TimelineSources

/// A profile's resolvers (decision 0002, "Resolvers"): one set for both lists. Only the list shown sends windows (the
/// other applies nothing), and what the resolvers bring reaches both, which may show the same posts.
@MainActor
enum ProfileResolvers {
  static func connect(_ resolvers: Resolvers?, to lists: [HomeTimelineSource]) -> ResolversFeed? {
    guard let resolvers else { return nil }
    let feed = ResolversFeed(resolvers)
    for list in lists { list.resolverFeed = feed }
    feed.results = Task { [weak first = lists.first, weak last = lists.last] in
      for await results in await resolvers.results() {
        first?.receive(resolved: results)
        if last !== first { last?.receive(resolved: results) }
      }
    }
    return feed
  }

  /// The lists and their resolvers follow the sync's mobile data mode (R7).
  static func follow(_ sync: any AccountSync, into lists: [HomeTimelineSource]) -> Task<Void, Never> {
    let weakLists = lists.map(WeakList.init)
    return Task {
      var told = false
      var mobileData = false
      for await state in await sync.states() where !told || state.mobileData != mobileData {
        (told, mobileData) = (true, state.mobileData)
        for list in weakLists { list.source?.setMobileData(state.mobileData) }
      }
    }
  }

  @MainActor
  private final class WeakList {
    weak var source: HomeTimelineSource?
    init(_ source: HomeTimelineSource) { self.source = source }
  }
}
