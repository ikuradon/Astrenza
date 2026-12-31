import ContentParser
import NostrKit

/// What a timeline the user defined shows of the posts it is made of (docs/spec.md, "Timelines"): those for which all of
/// this holds. It is the same list with fewer rows, so every read, batch and count of it asks here, and a count is always
/// what the list shows.
public struct HomeCondition: Hashable, Sendable {
  /// What sort of posts. The names are what is stored.
  public enum Sort: String, Hashable, Sendable, CaseIterable {
    case everything
    /// Posts with a picture or a video.
    case media
    /// Posts with a web link that is neither.
    case links
    /// Reposts only.
    case reposts
  }

  public var sort: Sort
  /// The text has all of them, as the search on this device finds them.
  public var words: SearchWords?
  /// The text has none of them, as a muted word is found.
  public var without: SearchWords?
  /// The post is in one of these languages (`PostLanguages`), or nobody can say in which it is. Empty: in any.
  public var languages: Set<String>

  public init(
    _ sort: Sort = .everything, words: SearchWords? = nil, without: SearchWords? = nil, languages: Set<String> = []
  ) {
    (self.sort, self.words, self.without, self.languages) = (sort, words, without, languages)
  }

  /// Every post fits.
  public var isEmpty: Bool { self == Self() }

  /// The kinds the store is asked for: where they say it all, no other post is read.
  public var kinds: [Int] { sort == .reposts ? [6] : [1, 6] }

  /// Whether a repost can be judged only by the post it is about.
  public var asksWhatIsReposted: Bool { self != Self(.reposts) }

  public enum Verdict: Hashable, Sendable {
    case fits
    case doesNotFit
    /// A repost of a post that is not stored: nobody can say yet.
    case unknown
  }

  /// Whether the list shows `event`. A repost counts as its stored post, `target`, never as the copy in its own content,
  /// whose signature nobody checked (decision 0005).
  public func judge(_ event: Event, target: Event? = nil, languages: PostLanguages) -> Verdict {
    switch event.kind {
    case 1: return sort != .reposts && allows(event, languages: languages) ? .fits : .doesNotFit
    case 6 where !asksWhatIsReposted: return .fits
    case 6:
      if let target { return allows(target, languages: languages) ? .fits : .doesNotFit }
      return Repost(event: event)?.target == nil ? .doesNotFit : .unknown
    default: return .doesNotFit
    }
  }

  /// Whether a repost of `post` is shown. Media and links are judged by the parts the row draws, so the two never
  /// disagree. The language comes last: it takes the longest to tell.
  public func allows(_ post: Event, languages known: PostLanguages) -> Bool {
    guard post.isDrawnAsPost else { return false }
    switch sort {
    case .everything, .reposts: break
    case .media: guard Self.mayHaveLink(post), NoteContent(event: post).hasMedia else { return false }
    case .links: guard Self.mayHaveLink(post), NoteContent(event: post).hasLink else { return false }
    }
    if words != nil || without != nil {
      let text = FoldedText(post.postText)
      guard words?.areIn([text]) != false, without?.isAnyIn(text) != true else { return false }
    }
    guard !languages.isEmpty else { return true }
    let found = known.languages(of: post)
    return found.isEmpty || !found.isDisjoint(with: languages)
  }

  /// Most posts have no link: they are not split into parts for it. An `imeta` tag brings a picture the text does not
  /// name.
  private static func mayHaveLink(_ event: Event) -> Bool {
    if event.tags.contains(where: { $0.name == "imeta" }) { return true }
    let text = event.content.utf8
    var rest = text[...]
    while let colon = rest.firstIndex(of: UInt8(ascii: ":")) {
      rest = rest[text.index(after: colon)...]
      if rest.starts(with: "//".utf8) { return true }
    }
    return false
  }
}
