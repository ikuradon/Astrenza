import HomeTimeline
import NostrKit

/// What people did with the opened post, as the row under it says it.
public struct PostThreadReactions: Hashable, Sendable {
  /// One emoji, and how many reacted with it.
  public struct Chip: Hashable, Sendable, Identifiable {
    public let emoji: ReactionEmoji
    public let count: Int
    /// The account is one of them.
    public let isOwn: Bool
    /// What a tap changes: the post. Of an article that was changed while its page is open the newest version, or those
    /// the account reacted to with it.
    public let posts: [EventID]
    /// The set of emoji it is from, when a reaction says so.
    public var set: EventCoordinate?

    public var id: String { emoji.id }
  }

  /// The post they are about, an article as the page was opened with it.
  public let post: EventID
  public var chips: [Chip] = []
  /// Emoji there is no room for: the list of who reacted has them all.
  public var others = 0
  public var reposts = 0
  public var isReposted = false
  /// Posts that quote it; `quotesAreCut`: it is the least there are.
  public var quotes = 0
  public var quotesAreCut = false
  /// What the post got in zaps; `nil` while it is not known to have got any.
  public var satoshis: Int64?
  /// The numbers are the least there are: relays have more than was read, or one that was asked said nothing.
  public var isCut = false
  /// How many reactions a relay says it has, where that is more than were read.
  public var counted: Int?
  /// Counts the pictures that became ready in the image cache, so the row draws again.
  public var picturesReady = 0

  public init(post: EventID) { self.post = post }

  /// Somebody did something with the post since `before`: a number of it grew.
  func hasMore(than before: Self) -> Bool {
    let counts = Dictionary(before.chips.map { ($0.emoji, $0.count) }) { first, _ in first }
    return others > before.others || reposts > before.reposts || quotes > before.quotes
      || satoshis ?? 0 > before.satoshis ?? 0 || chips.contains { $0.count > counts[$0.emoji] ?? 0 }
  }

  /// Emoji shown, at most, beside the account's own: each may be a picture to load, and anybody can send any number.
  static let maximumChips = 24
}

extension PostReactions {
  /// The people the menu of a chip names, and those of all chips: they are looked up before anybody asks who it was.
  public static let namedOfEach = 8
  static let namedInAll = 80

  /// The first to name of each emoji and of the reposts, and the makers of the sets the emoji are from.
  var named: [PublicKey] {
    (groups.map(\.people) + [reposters]).flatMap { $0.prefix(Self.namedOfEach) }.prefix(Self.namedInAll)
      + groups.prefix(PostThreadReactions.maximumChips).compactMap(\.set?.pubkey)
  }
}

/// How many events relays say they have of a post (NIP-45), where they have more than was fetched.
public struct PostCounts: Hashable, Sendable {
  public var reactions: Int?
  public var reposts: Int?
  public var replies: Int?

  public init(reactions: Int? = nil, reposts: Int? = nil, replies: Int? = nil) {
    (self.reactions, self.reposts, self.replies) = (reactions, reposts, replies)
  }
}

/// What the list of who did something with a post is open at.
public enum PostReactionsPart: Hashable, Sendable, Identifiable {
  case reaction(ReactionEmoji)
  case reposts
  case zaps

  public var id: Self { self }
}
