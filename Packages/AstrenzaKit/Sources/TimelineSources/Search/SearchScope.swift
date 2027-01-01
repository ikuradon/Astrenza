import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import SyncCore

/// The list a search stays in (docs/spec.md, "Search and hashtags"): somebody's posts, or what a timeline shows, with
/// the people it showed when the search was opened (`HomeFeed.scope`).
public struct SearchScope: Sendable {
  /// The person whose posts are searched; `nil`: a timeline is.
  public let person: PublicKey?
  /// The relays the timeline is about: one of them must have sent a post of it, and no other is asked. Empty: that makes
  /// no difference.
  public let seenOn: Set<RelayURL>
  /// The posts of the list, by what the store can tell, and by what their text says.
  private let posts: Filter
  private let condition: HomeCondition
  private let languages: PostLanguages
  private let account: PublicKey?

  /// What `person` wrote.
  public init(postsOf person: PublicKey) {
    self.init(
      posts: Filter(authors: [person], kinds: [1]), seenOn: [], condition: HomeCondition(), languages: PostLanguages(),
      account: nil, person: person)
  }

  /// `posts`, `seenOn` and the rest as the timeline's reads have them (`HomeNarrowReads`).
  init(
    posts: Filter, seenOn: Set<RelayURL>, condition: HomeCondition, languages: PostLanguages, account: PublicKey?,
    person: PublicKey? = nil
  ) {
    (self.posts, self.seenOn, self.condition, self.languages) = (posts, seenOn, condition, languages)
    (self.account, self.person) = (account, person)
  }

  // MARK: On this device

  /// The next events of the list, newest first: posts, and the reposts of some.
  func page(of store: any EventStore, below place: TimelineCursor?, limit: Int) throws -> [Event] {
    // A read with no author walks the whole time index.
    guard posts.authors?.isEmpty != true else { return [] }
    var filter = posts
    filter.kinds = posts.kinds?.filter(condition.kinds.contains)
    guard !seenOn.isEmpty else {
      return try store.timelinePage(
        matching: filter, from: place, direction: .older, inclusive: false, limit: limit)
    }
    let sent = SentFilter(filter, by: seenOn, for: account.flatMap { TimelineSearch(posts, of: $0) })
    return try store.timelinePage(matching: sent, from: place, direction: .older, inclusive: false, limit: limit)
  }

  /// Whether the list shows `event`, a repost by what the post `reposted` says.
  func shows(_ event: Event, reposted: Event?) -> Bool {
    condition.judge(event, target: reposted, languages: languages) == .fits
  }

  // MARK: On relays

  /// A relay can find posts of the list by their words: not in one of reposts alone, whose own text is empty.
  public var isOnRelays: Bool { posts.kinds?.contains(1) != false && condition.kinds.contains(1) }

  /// The questions for `words`: the list's own filter with them, for posts alone. What they find is judged by all the
  /// rest (`holds`). More than one only for a list of many people, whose names do not fit into a message many relays take
  /// (`PostFilter.valueLimit`).
  public func questions(_ words: String) -> [QuerySpec] {
    let search = [posts.search, words].compactMap(\.self).joined(separator: " ")
    let all = QuerySpec(
      authors: [], kinds: [1], tags: posts.tagValues, search: search, pages: 1, recordsCoverage: false)
    guard let people = posts.authors else { return [all] }
    return stride(from: 0, to: people.count, by: PostFilter.valueLimit).map { start in
      var some = all
      some.authors = Array(people[start...].prefix(PostFilter.valueLimit))
      return some
    }
  }

  /// A post a relay found is one of the list: nobody else says so.
  func holds(_ post: Event) -> Bool { post.kind == 1 && posts.admits(post) && shows(post, reposted: nil) }
}
