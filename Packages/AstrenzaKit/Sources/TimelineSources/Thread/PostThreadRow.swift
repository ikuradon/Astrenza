import HomeTimeline
import NostrKit
import SyncCore

/// One row of a post's detail (docs/spec.md, "Post detail").
public enum PostThreadRow: Hashable, Sendable {
  /// The parents collapsed above the nearest ones.
  case earlier(count: Int)
  /// A post above the opened one. `continues`: another row of the conversation stands above it.
  case parent(PostThreadPlace, continues: Bool)
  case opened(PostThreadPlace, isReply: Bool)
  /// What people did with the opened post. A row of its own: it comes late and grows, under the text being read.
  case reactions(PostThreadReactions)
  /// Between the post and its replies.
  case replies(PostThreadReplies)
  case reply(PostThreadPlace)
  /// Under the replies: what asking for them is doing. `isEmpty`: there are none.
  case end(ConversationWalk.Status, isEmpty: Bool)

  /// Whether the row keeps its height as it becomes `next`, a row of the same id. The opened post is measured whenever it
  /// changes: its text is drawn whole. So are the reactions, which wrap.
  func keepsHeight(as next: PostThreadRow) -> Bool {
    switch (self, next) {
    case (.parent(let old, _), .parent(let new, _)), (.reply(let old), .reply(let new)): old.keepsHeight(as: new)
    case (.earlier, .earlier), (.replies, .replies), (.end, .end): true
    default: false
    }
  }

  public var place: PostThreadPlace? {
    switch self {
    case .parent(let place, _), .opened(let place, _), .reply(let place): place
    case .earlier, .reactions, .replies, .end: nil
    }
  }

  /// The post it draws; `nil` when its place shows none.
  public var post: HomePost? { place?.post }

  /// The same row, which draws `post` in its place.
  func with(_ post: HomePost) -> PostThreadRow {
    switch self {
    case .parent(let place, let continues):
      .parent(PostThreadPlace(entry: place.entry, post: post), continues: continues)
    case .opened(let place, let isReply): .opened(PostThreadPlace(entry: place.entry, post: post), isReply: isReply)
    case .reply(let place): .reply(PostThreadPlace(entry: place.entry, post: post))
    case .earlier, .reactions, .replies, .end: self
    }
  }

  /// Whether a line ends it: what is joined by the lines between a post and its answers is not cut by one.
  public var endsWithLine: Bool {
    switch self {
    // The reactions follow a post that shows.
    case .opened(let place, _): place.post == nil
    case .reactions: true
    case .reply(let place): place.entry.endsBranch
    case .earlier, .parent, .replies, .end: false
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
  public var isEmpty = true

  public init(status: ConversationWalk.Status = .looking, isEmpty: Bool = true) {
    (self.status, self.isEmpty) = (status, isEmpty)
  }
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
}
