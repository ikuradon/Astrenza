import HomeTimeline
import NostrKit
import SyncCore
import TimelineRows

/// One row of a post's detail (docs/spec.md, "Post detail").
public enum PostThreadRow: Hashable, Sendable {
  /// The parents collapsed above the nearest ones.
  case earlier(count: Int)
  /// A post above the opened one. `continues`: another row of the conversation stands above it.
  case parent(PostThreadPlace, continues: Bool)
  /// The opened post, or with cards one of the rows it has then (`HomePostPart`).
  case opened(PostThreadPlace, isReply: Bool, HomePostPart)
  /// A card of the opened post, whose place it is in: a post that has nothing else.
  case card(PostThreadPlace, HomePost)
  /// What people did with the opened post. A row of its own: it comes late and grows, under the text being read.
  case reactions(PostThreadReactions)
  /// Between the post and its replies.
  case replies(PostThreadReplies)
  case reply(PostThreadPlace)
  /// Under the replies: what came of asking for them.
  case end(ConversationWalk.Status)

  /// The rows of the opened post, in order. The first has the post's own id, which its place on the screen goes by.
  static func opened(
    _ place: PostThreadPlace, isReply: Bool, card: (EventID) -> HomePost?
  ) -> [(id: TimelineRowID, row: PostThreadRow)] {
    let id = place.entry.id
    return (place.post?.shownParts ?? [.whole]).enumerated().compactMap { index, part in
      if case .card(let id) = part {
        return card(id).map { (HomeTimelineSource.rowID(id), .card(place, $0)) }
      }
      let row = index == 0 ? HomeTimelineSource.rowID(id) : TimelineRowID("\(id.hex)-\(index)")
      return (row, .opened(place, isReply: isReply, part))
    }
  }

  /// Whether the row keeps its height as it becomes `next`, a row of the same id. The opened post is measured whenever it
  /// changes, or where it has cards its author and the words up to the first: its text is drawn whole. So are the
  /// reactions, which wrap.
  func keepsHeight(as next: PostThreadRow) -> Bool {
    switch (self, next) {
    case (.parent(let old, _), .parent(let new, _)), (.reply(let old), .reply(let new)): old.keepsHeight(as: new)
    case (.earlier, .earlier), (.replies, .replies), (.end, .end): true
    case (.card(_, let old), .card(_, let new)):
      HomeTimelineSource.layout(of: old) == HomeTimelineSource.layout(of: new)
    case (.opened(let old, _, let part), .opened(let new, _, let next)) where part == next:
      Self.keepsHeight(part, old.post.map(HomeTimelineSource.layout), new.post.map(HomeTimelineSource.layout))
    default: false
    }
  }

  private static func keepsHeight(_ part: HomePostPart, _ old: HomeRowLayout?, _ new: HomeRowLayout?) -> Bool {
    switch part {
    case .text: old?.mentions == new?.mentions
    case .media: old?.media == new?.media
    case .more, .foot: true
    case .whole, .head, .card: false
    }
  }

  public var place: PostThreadPlace? {
    switch self {
    case .parent(let place, _), .opened(let place, _, _), .card(let place, _), .reply(let place): place
    case .earlier, .reactions, .replies, .end: nil
    }
  }

  /// The post it draws, or a part of; `nil` when its place shows none.
  public var post: HomePost? { place?.post }

  /// The post whose pictures, people and card the row needs.
  var wanted: EventID? {
    if case .card(_, let card) = self { card.id } else { place?.entry.id }
  }

  public var isOpened: Bool {
    switch self {
    case .opened, .card: true
    case .earlier, .parent, .reactions, .replies, .reply, .end: false
    }
  }

  /// A card or a picture of the opened post takes another height for what arrived: not for what a tap on "Show" uncovers.
  func growsByItself(after shown: PostThreadRow) -> Bool {
    switch (shown, self) {
    case (.card(_, let old), .card(_, let new)):
      old.card?.revealed == new.card?.revealed && !shown.keepsHeight(as: self)
    case (.opened(_, _, .media), .opened(_, _, .media)): !shown.keepsHeight(as: self)
    default: false
    }
  }

  /// The same row, which draws `post` in its place; the opened post has no quote that could wait.
  func with(_ post: HomePost) -> PostThreadRow {
    switch self {
    case .parent(let place, let continues):
      .parent(PostThreadPlace(entry: place.entry, post: post), continues: continues)
    case .reply(let place): .reply(PostThreadPlace(entry: place.entry, post: post))
    case .earlier, .opened, .card, .reactions, .replies, .end: self
    }
  }

  /// Whether a line ends it: what is joined by the lines between a post and its answers is not cut by one.
  public var endsWithLine: Bool {
    switch self {
    // The reactions follow a post that shows.
    case .opened(let place, _, _): place.post == nil
    case .reactions: true
    case .reply(let place): place.entry.endsBranch
    case .earlier, .parent, .card, .replies, .end: false
    }
  }
}

/// A place of the conversation with its post, when it can be shown.
public struct PostThreadPlace: Hashable, Sendable {
  public let entry: PostThread.Entry
  public let post: HomePost?

  public init(entry: PostThread.Entry, post: HomePost?) { (self.entry, self.post) = (entry, post) }

  func keepsHeight(as next: PostThreadPlace) -> Bool {
    guard entry.depth == next.entry.depth, entry.saysWhom == next.entry.saysWhom else { return false }
    switch (post, next.post) {
    case (nil, nil): return entry.missing == next.entry.missing
    case (let old?, let new?): return HomeTimelineSource.layout(of: old) == HomeTimelineSource.layout(of: new)
    default: return false
    }
  }
}

/// What the line between the post and its replies says.
public struct PostThreadReplies: Hashable, Sendable {
  public var status = ConversationWalk.Status.looking
  /// No row stands under it, not even the place of a missing one.
  public var isEmpty = true
  /// How many there are, unless `isAtLeast`.
  public var count = 0

  public init(status: ConversationWalk.Status = .looking, isEmpty: Bool = true, count: Int = 0) {
    (self.status, self.isEmpty, self.count) = (status, isEmpty, count)
  }

  /// There may be more: a relay is still asked, has more than was fetched, or said nothing.
  public var isAtLeast: Bool { status != .complete }
}

/// A tap inside a row of a post's detail.
public enum PostThreadAction: Hashable, Sendable {
  /// Show the parents that are collapsed.
  case showEarlier
  /// Up to the post the opened one answers.
  case showParent
  /// The row under the replies: try the relays again, or load more.
  case askAgain
  /// Who reacted, reposted or zapped, from this part on.
  case showPeople(PostReactionsPart)
  /// Another emoji to react with.
  case chooseReaction
  /// The set of emoji a reaction is from.
  case showEmojiSet(EventCoordinate)
}
