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

  /// What the source's end needs from the sync's state. `subject`: the timeline's, when its posts are not Home's.
  static func endConditions(_ state: SyncState, of subject: TimelineSubject?) -> HomeEndConditions {
    var conditions = HomeEndConditions()
    conditions.started = state.plan != nil
    conditions.homeFloor = state.homeFloor
    conditions.pathAvailable = state.paused != .networkPathDown
    conditions.costly = state.meteredPath || state.mobileData
    conditions.people = peopleNote(state.discovery, of: subject)
    if subject?.asked?.search != nil {
      // No words go to a relay before it said that it searches: until then nobody knows if there is one to ask.
      if state.leftOut.values.contains(.notConnected) { conditions.started = false }
      conditions.noRelayReason = SearchTimelineNotice.whyNoRelay(state)
    }
    return conditions
  }

  private static func peopleNote(_ discovery: DiscoveryState, of subject: TimelineSubject?) -> PeopleNote? {
    if let list = discovery.list {
      return list.isEmpty ? .namesNobody(hiding: list.hasPrivatePart) : list.hasPrivatePart ? .hidesPeople : nil
    }
    guard discovery.missesFollowList else { return nil }
    return if case .list = subject { .missesList } else { .missesFollowList }
  }
}
