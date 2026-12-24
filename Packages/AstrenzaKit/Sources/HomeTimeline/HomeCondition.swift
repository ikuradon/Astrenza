import ContentParser
import NostrKit

/// What a timeline the user defined shows of Home (docs/spec.md, "Timelines"). It is Home's own list with fewer rows, so
/// every read, batch and count of it asks here, and a count is always what the list shows.
public enum HomeCondition: Hashable, Sendable {
  /// Posts with a picture or a video.
  case media
  /// Posts with a web link that is neither.
  case links
  /// Reposts only.
  case reposts
  /// Posts whose text has all the words, as the search on this device finds them.
  case words(SearchWords)

  /// The kinds the store is asked for: where they say it all, no other post is read.
  public var kinds: [Int] { self == .reposts ? [6] : [1, 6] }

  public enum Verdict: Hashable, Sendable {
    case fits
    case doesNotFit
    /// A repost of a post that is not stored: nobody can say yet.
    case unknown
  }

  /// Whether the list shows `event`. A repost counts as its stored post, `target`, never as the copy in its own content,
  /// whose signature nobody checked (decision 0005).
  public func judge(_ event: Event, target: Event? = nil) -> Verdict {
    switch (event.kind, self) {
    case (6, .reposts): return .fits
    case (1, _): return shows(event) ? .fits : .doesNotFit
    case (6, _):
      if let target { return target.kind == 1 && shows(target) ? .fits : .doesNotFit }
      return Repost(event: event)?.target == nil ? .doesNotFit : .unknown
    default: return .doesNotFit
    }
  }

  /// Media and links are judged by the parts the row draws, so the two never disagree.
  private func shows(_ event: Event) -> Bool {
    switch self {
    case .media: Self.mayHaveLink(event) && NoteContent(event: event).hasMedia
    case .links: Self.mayHaveLink(event) && NoteContent(event: event).hasLink
    case .reposts: false
    case .words(let words): words.areIn([FoldedText(event.content)])
    }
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
