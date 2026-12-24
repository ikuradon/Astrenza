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
  /// Between the post and its replies.
  case replies(PostThreadReplies)
  case reply(PostThreadPlace)
  /// Under the replies: what asking for them is doing. `isEmpty`: there are none.
  case end(ConversationWalk.Status, isEmpty: Bool)

  /// Whether the row keeps its height as it becomes `next`, a row of the same id. The opened post is measured whenever it
  /// changes: its text is drawn whole.
  func keepsHeight(as next: PostThreadRow) -> Bool {
    switch (self, next) {
    case (.parent(let old, _), .parent(let new, _)), (.reply(let old), .reply(let new)): old.keepsHeight(as: new)
    case (.earlier, .earlier), (.replies, .replies), (.end, .end): true
    default: false
    }
  }

  var place: PostThreadPlace? {
    switch self {
    case .parent(let place, _), .opened(let place, _), .reply(let place): place
    case .earlier, .replies, .end: nil
    }
  }

  /// The post it draws; `nil` when its place shows none.
  public var post: HomePost? { place?.post }

  /// Whether a line ends it: what is joined by the lines between a post and its answers is not cut by one.
  public var endsWithLine: Bool {
    switch self {
    case .opened: true
    case .reply(let place): place.entry.endsBranch
    case .earlier, .parent, .replies, .end: false
    }
  }
}

/// A place of the conversation with its post, when it can be shown.
public struct PostThreadPlace: Hashable, Sendable {
  public let entry: PostThread.Entry
  public let post: HomePost?
  /// Whom the post answers, where the row says it.
  public let answers: Whom?

  /// `author` is `nil` when nothing says who wrote the post answered, `name` while no profile of theirs is stored.
  public struct Whom: Hashable, Sendable {
    public let author: PublicKey?
    public let name: String?

    public init(author: PublicKey?, name: String?) { (self.author, self.name) = (author, name) }
  }

  public init(entry: PostThread.Entry, post: HomePost?, answers: Whom? = nil) {
    (self.entry, self.post, self.answers) = (entry, post, answers)
  }

  func keepsHeight(as next: PostThreadPlace) -> Bool {
    guard entry.depth == next.entry.depth, (answers == nil) == (next.answers == nil) else { return false }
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
  /// What the post got in zaps.
  public var satoshis: Int64?

  public init(status: ConversationWalk.Status = .looking, isEmpty: Bool = true, satoshis: Int64? = nil) {
    (self.status, self.isEmpty, self.satoshis) = (status, isEmpty, satoshis)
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
}
