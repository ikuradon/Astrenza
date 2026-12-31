import Foundation
import ResolverCore
import Resolvers
import TimelineSources

/// A profile's resolvers (decision 0002, "Resolvers"): one set for all its lists. Only the list shown sends windows
/// (the others apply nothing), and what the resolvers bring reaches each, since they may show the same posts.
@MainActor
enum ProfileResolvers {
  static func connect(_ resolvers: Resolvers?, to lists: [HomeTimelineSource]) -> ResolversFeed? {
    guard let resolvers else { return nil }
    let feed = ResolversFeed(resolvers)
    for list in lists { list.resolverFeed = feed }
    let weakLists = lists.map(WeakList.init)
    feed.results = Task {
      for await results in await resolvers.results() {
        for list in weakLists { list.source?.receive(resolved: results) }
      }
    }
    return feed
  }

  /// The lists and their resolvers follow the sync's mobile data mode (R7).
  static func follow(_ sync: any AccountSync, into lists: [HomeTimelineSource]) -> Task<Void, Never> {
    let weakLists = lists.map(WeakList.init)
    return Task {
      var told: ResolveNetwork?
      for await state in await sync.states() where state.resolveNetwork != told {
        told = state.resolveNetwork
        for list in weakLists { list.source?.setMobileData(state.mobileData, picturesWait: state.picturesWait) }
      }
    }
  }

  @MainActor
  private final class WeakList {
    weak var source: HomeTimelineSource?
    init(_ source: HomeTimelineSource) { self.source = source }
  }
}
