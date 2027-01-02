import NostrKit
import Store
import TimelineSources

// A clean-up of the account shown (docs/spec.md, "Storage"): what its screens hold of the store stays there, because a
// list that reads the store again would lose the row, and the post being read would move.
extension AccountTabsModel {
  /// What a step may delete now, once Home's place is saved: the store knows no newer one than the last save.
  func retentionPolicy(before second: Int64, keeping drafts: Set<EventID>, from: Int64) async -> RetentionPolicy {
    await placeSaved?.value
    await home.savePositionNow()
    return RetentionPolicy(
      before: second, accounts: [session.account],
      keptEvents: drafts.union(session.writer.drafts.targets).union(heldPosts),
      shownDownTo: home.source?.reachesDownTo, from: from)
  }

  /// The posts of every open screen but Home's list, which holds everything down to where it reaches.
  var heldPosts: Set<EventID> {
    let lists = [mentions.source].compactMap(\.self) + profile.lists
    return Set(lists.flatMap(\.heldPosts) + search.source.heldPosts + pushed.values.flatMap(\.heldPosts))
  }
}

extension PushedScreen {
  @MainActor fileprivate var heldPosts: [EventID] {
    switch self {
    case .profile(let model), .hashtag(let model, _): model.lists.flatMap(\.heldPosts)
    // Also what it was opened with, before it read anything: a repost is where its detail begins.
    case .post(let model): [model.named.id].compactMap(\.self) + model.source.heldPosts
    case .pins(let model): model.source.heldPosts
    case .collected(let model): model.source.heldPosts
    // Also the post itself, which its quotes show and are asked for by.
    case .quotes(let model): [model.post] + model.source.heldPosts
    case .around(let model): model.source?.heldPosts ?? []
    case .search(let model): model.source.heldPosts
    case .home(let model, _): model.source?.heldPosts ?? []
    case .narrowed(let narrowed): narrowed.model.source?.heldPosts ?? []
    case .conversation, .messageRequests, .messageRelays, .followed, .diagnostics, .unrouted: []
    }
  }
}
