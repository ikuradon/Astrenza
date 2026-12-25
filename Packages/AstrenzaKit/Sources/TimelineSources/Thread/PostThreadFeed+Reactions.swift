import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What the store holds of the reactions to an opened post and its reposts.
public struct PostReactionsRead: Sendable {
  /// Counts the feed's reads, so an older one never replaces a newer one.
  let number: Int
  let post: EventID
  let reactions: PostReactions
  /// The events read, which a deletion may name.
  let ids: Set<EventID>
  /// The stored profiles of the people the menus name.
  let profiles: [Event]
  /// The store may hold more.
  let isCut: Bool
}

extension PostThreadFeed {
  /// Reactions and reposts read, at most, the newest.
  static let reactionLimit = 5_000

  /// The reactions to `id`, or to the post it reposts.
  public func readReactions(to id: EventID, mutes: MuteRules = .none) throws -> PostReactionsRead {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let opened = try opened(by: id)
    let events = try store.events(
      matching: Filter(kinds: PostReactions.kinds, tagValues: ["e": [opened.hex]], limit: Self.reactionLimit))
    let named = events.map(\.id.hex)
    let deletions = named.isEmpty ? [] : try store.events(matching: Filter(kinds: [5], tagValues: ["e": named]))
    let reactions = PostReactions(
      to: opened, among: events + deletions, leftOut: mutes.people, loadable: HomeTimelineSource.isLoadable)
    return PostReactionsRead(
      number: nextRead(), post: opened, reactions: reactions, ids: Set(events.map(\.id)),
      profiles: try profiles(of: reactions.named),
      isCut: events.count >= Self.reactionLimit)
  }

  /// The stored profiles (kind 0) of `people`.
  public func profiles(of people: [PublicKey]) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return people.isEmpty ? [] : try store.events(matching: Filter(authors: people, kinds: [0]))
  }
}
