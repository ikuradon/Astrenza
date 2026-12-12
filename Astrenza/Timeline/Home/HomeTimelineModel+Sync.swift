import Foundation
import HomeTimeline
import Resolvers
import Sync
import SyncCore

// What a run of `HomeTimelineModel` connects its source to: the sync's states and the resolvers.
extension HomeTimelineModel {
  /// The gap rows follow the sync's gaps, and the resolvers and the rows its mobile data mode (R7), told `mobileData`
  /// already.
  static func follow(
    _ sync: any AccountSync, into source: HomeTimelineSource, mobileData told: Bool
  ) -> Task<Void, Never> {
    Task { [weak source] in
      var mobileData = told
      for await state in await sync.states() {
        source?.showGaps(state.gaps)
        guard state.mobileData != mobileData else { continue }
        mobileData = state.mobileData
        ResolverDisplay.shared.mobileData = mobileData
        source?.setMobileData(mobileData)
      }
    }
  }

  /// The run's resolvers (decision 0002, "Resolvers"): the source sends them its rows' jobs in order, a box's tap in
  /// mobile data mode reaches them, and what they bring reaches the source, which applies it in its next tick.
  static func connect(_ resolvers: Resolvers?, to source: HomeTimelineSource) -> ResolversFeed? {
    guard let resolvers else { return nil }
    let feed = ResolversFeed(resolvers)
    source.resolverFeed = feed
    ResolverDisplay.shared.tap = { [weak source] job in source?.resolverFeed?.send(.tapped(job)) }
    feed.results = Task { [weak source] in
      for await results in await resolvers.results() { source?.receive(resolved: results) }
    }
    return feed
  }

  /// The sync's first state on a new source: its gaps show with the first page, and its mobile data mode holds from
  /// the first window on.
  static func show(_ first: SyncState, on source: HomeTimelineSource) {
    source.showGaps(first.gaps)
    ResolverDisplay.shared.mobileData = first.mobileData
    source.setMobileData(first.mobileData)
  }

  /// The sync's first state (none: an empty one).
  static func firstState(_ sync: any AccountSync) async -> SyncState {
    for await state in await sync.states() { return state }
    return SyncState()
  }
}
