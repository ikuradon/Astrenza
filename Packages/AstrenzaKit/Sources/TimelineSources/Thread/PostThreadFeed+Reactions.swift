import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What the store holds of the reactions to an opened post, its reposts and its quotes.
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
  /// The posts that quote it, without those a mute leaves out; `quotesAreCut`: the store may hold more.
  let quotes: Int
  let quotesAreCut: Bool
}

extension PostThreadFeed {
  /// Reactions and reposts read, at most, the newest.
  static let reactionLimit = 5_000
  /// Notes read to count the quotes, at most, by either tag.
  static let quoteLimit = 1_000

  /// The reactions to `name`, or to the post it reposts, and what quotes it.
  public func readReactions(to name: PostName, mutes: MuteRules = .none) throws -> PostReactionsRead {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let opened = try opened(by: name).id
    let events = try store.events(
      matching: Filter(kinds: PostReactions.kinds, tagValues: ["e": [opened.hex]], limit: Self.reactionLimit))
    let quotes = try PostQuotesFeed.page(of: opened, in: store, below: nil, limit: Self.quoteLimit)
    let named = (events + quotes.events).map(\.id.hex)
    let deletions = named.isEmpty ? [] : try store.events(matching: Filter(kinds: [5], tagValues: ["e": named]))
    let reactions = PostReactions(
      to: opened, among: events + deletions, leftOut: mutes.people, loadable: HomeTimelineSource.isLoadable)
    let muted = mutes.verdict(on: quotes.events).ids
    let shown = quotes.events.filter { !muted.contains($0.id) && !HomeStoreReads.isDeleted($0, by: deletions) }
    return PostReactionsRead(
      number: nextRead(), post: opened, reactions: reactions, ids: Set((events + quotes.events).map(\.id)),
      profiles: try profiles(of: reactions.named), isCut: events.count >= Self.reactionLimit, quotes: shown.count,
      quotesAreCut: quotes.next != nil)
  }

  /// The stored profiles (kind 0) of `people`.
  public func profiles(of people: [PublicKey]) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return people.isEmpty ? [] : try store.events(matching: Filter(authors: people, kinds: [0]))
  }
}
