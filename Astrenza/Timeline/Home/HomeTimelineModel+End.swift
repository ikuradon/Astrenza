import HomeTimeline
import Sync
import SyncCore
import TimelineSources

// MARK: - Older posts at the end

extension HomeTimelineModel {
  /// The end row's reason after a read of the store failed.
  static let olderProblem = String(localized: "The timeline could not read this device's store.")

  /// The source loads older posts by itself (`HomeTimelineSource+End`): the next page from the feed's store, the next
  /// slice of time from the sync, whose posts it then reads from the store. A rebuilt list starts at its window's end
  /// again: what an earlier list asked is covered, so the sync answers it without asking a relay.
  static func loadOlder(on source: HomeTimelineSource, from feed: HomeFeed, sync: any TimelinePosts) {
    source.loadsOlderPosts(
      read: { [weak source] request in
        Task {
          do {
            let page = try await feed.older(request)
            source?.olderLoaded(page, for: request)
          } catch {
            source?.olderFailed(olderProblem, for: request)
          }
        }
      },
      ask: { [weak source] request in
        Task {
          let result = await sync.loadOlder(
            through: request.through, span: request.span, tapped: request.tapped, below: nil)
          source?.olderSliceEnded(result, for: request)
        }
      })
  }

  /// What the source's end needs from the sync's state.
  static func endConditions(_ state: SyncState) -> HomeEndConditions {
    var conditions = HomeEndConditions()
    conditions.started = state.plan != nil
    conditions.homeFloor = state.homeFloor
    conditions.pathAvailable = state.paused != .networkPathDown
    conditions.costly = state.meteredPath || state.mobileData
    conditions.missesFollowList = state.discovery.missesFollowList
    return conditions
  }
}
