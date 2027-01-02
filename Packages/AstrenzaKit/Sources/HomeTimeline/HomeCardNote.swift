import NostrKit
import ResolverCore

/// The card of a quoted note (a kind 1's quote) or a reposted note (a kind 6's target): the note it shows, or why it
/// shows none (decision 0002, "Resolvers", by-id reads, and "Quote cards"). A quote card sizes to its note (`post`):
/// one small card of a fixed height in every state without one, the note's content warning with its reveal, or the
/// note; a change between them changes the row's layout (`HomeRowLayout.quote`). A repost draws its stored kind 1 as a
/// full post (`HomePost.Body.repost`), and every other state in one placeholder of a fixed height: the note's arrival,
/// and its deletion after it showed, change the row's layout (`HomeRowLayout.repost`).
public struct HomeCardNote: Hashable, Sendable {
  public enum State: Hashable, Sendable {
    /// The note is not stored: a placeholder, asked for or not yet.
    case loading
    /// The stored note: its text, its deletion, its content warning's cover, or an unsupported kind
    /// (`HomeRepostedNote`).
    case note(HomeRepostedNote)
    /// Every relay asked answered without it.
    case notFound
    /// The lookup ended otherwise: a refusal, a timeout, no relay to ask.
    case failed
    /// The stored note is muted: the card says only that.
    case muted
  }

  /// The post the card shows, as this post names it: an article by its address, whatever its newest version is.
  public let name: PostName
  /// Where it may be found: what this post says about it.
  public let hints: NoteHints
  public var state: State
  /// The user revealed the content warning of the quoted note in this row of this list (a tap, one way).
  public var revealed = false
  /// The note was muted while the card drew it: the card keeps its box, with "Muted" in place of the note, until the
  /// next pull to refresh.
  public var isDimmed = false
  /// Who the note is by and whom it names is masked (`PeopleMask`).
  var masksPeople = false
  private var quoted: QuotedPost?

  public init(name: PostName, hints: NoteHints = NoteHints(), state: State = .loading) {
    self.name = name
    self.hints = hints
    self.state = state
  }

  public init(id: EventID, hints: NoteHints = NoteHints(), state: State = .loading) {
    self.init(name: .id(id), hints: hints, state: state)
  }

  /// A quote card's stored note as a post, with its author's profile and its resolver results, when it is of a kind that is
  /// drawn and its author did not delete it; `nil` in every other state and for a repost's card (its body draws the
  /// note). The post has no card of its own (`HomePost.quote` still names its quote): a quote card draws its note's quote
  /// as one line, never looked up.
  public var post: HomePost? {
    get { quoted?.post }
    set { quoted = newValue.map(QuotedPost.post) }
  }

  /// `HomeCardNote` sits inside `HomePost`, so the post it holds is boxed.
  private indirect enum QuotedPost: Hashable, Sendable {
    case post(HomePost)

    var post: HomePost {
      switch self {
      case .post(let post): post
      }
    }
  }

  /// The user did nothing to the card since it was `former`.
  fileprivate func isAsLeft(by former: HomeCardNote) -> Bool {
    (revealed, isDimmed, masksPeople) == (former.revealed, former.isDimmed, former.masksPeople)
  }

  /// The card says that the note is muted and nothing else of it, since before it drew the note or after that.
  public var isMuted: Bool { state == .muted || isDimmed }

  /// The stored note, when the card shows one.
  public var note: HomeRepostedNote? {
    if case .note(let note) = state { return note }
    return nil
  }
}

extension HomePost {
  /// The quote card stands between the words of the text: what follows it moves when the card changes its height.
  public var quoteStandsInText: Bool {
    blocks.contains { if case .quote = $0 { true } else { false } }
  }

  /// The same with the card that `shown`, the row as it stands on the screen, draws among the words, here or in the post a
  /// repost draws. What the user did to the note that card draws shows all the same: "Show", a mute, or a mask over who
  /// wrote it.
  public func keepingQuote(of shown: HomePost) -> HomePost {
    guard !shown.mute.isOneLine else { return self }
    var post = self
    if case .repost(let target, let targetAuthor, let drawn?) = body, let before = shown.repostedPost {
      post.body = .repost(target: target, targetAuthor: targetAuthor, post: drawn.keepingQuote(of: before))
    } else if quoteStandsInText, id == shown.id, !shown.isCovered, let card, let before = shown.card,
      before.post == nil || card.isAsLeft(by: before)
    {
      post.card = before
    }
    return post
  }
}
