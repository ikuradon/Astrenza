import NostrKit
import SyncCore

/// Which posts a list shows that opens at the newest and loads older ones by itself (`ProfileFeed`, `ProfileCoverage`):
/// a profile's or a hashtag's.
public enum PostListSubject: Hashable, Sendable {
  case author(PublicKey)
  /// In lower case, as NIP-24 has the tag written: posts tagged another way are found by nobody.
  case hashtag(String)

  /// Its stored posts.
  func filter(since: Int64?, until: Int64?) -> Filter {
    switch self {
    case .author(let author): Filter(authors: [author], kinds: [1, 6], since: since, until: until)
    case .hashtag(let tag): Filter(kinds: [1], tagValues: ["t": [tag]], since: since, until: until)
    }
  }

  /// The query whose coverage decides what the list shows: an author's posts with their deletions, or the hashtag's
  /// posts on the account's own read relays. What deletes those names no hashtag, so it cannot be asked for.
  public func spec(since: Int64 = ProfileCoverage.queryFloor, until: Int64? = nil) -> QuerySpec {
    switch self {
    case .author(let author): QuerySpec(authors: [author], kinds: [1, 5, 6], until: until, since: since)
    case .hashtag(let tag): QuerySpec(authors: [], kinds: [1], tags: ["t": [tag]], until: until, since: since)
    }
  }

  /// The event is the author's, or a post with the hashtag.
  public func holds(_ event: Event) -> Bool {
    switch self {
    case .author(let author): event.pubkey == author
    case .hashtag: filter(since: nil, until: nil).matches(event)
    }
  }
}
