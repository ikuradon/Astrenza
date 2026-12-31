import ContentParser
import NostrKit
import ResolverCore

/// Where a post sits in the home timeline: newest first, then by id (the store's order), so the order is stable.
public struct HomeOrder: Hashable, Comparable, Sendable {
  public let createdAt: Int64
  public let id: EventID

  public init(createdAt: Int64, id: EventID) {
    self.createdAt = createdAt
    self.id = id
  }

  /// `lhs` is shown above `rhs`.
  public static func < (lhs: HomeOrder, rhs: HomeOrder) -> Bool {
    lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.id < rhs.id
  }
}

/// What a home row shows of its author's stored profile (kind 0): the name and the NIP-30 emoji it uses, the avatar,
/// the NIP-05 address, and whether the author can be zapped. The banner is kept for the profile screen. Every part has
/// a reserved box in the row (decision 0002, "Resolvers"): the avatar, the two name lines, emoji the size of a line.
public struct HomeProfile: Hashable, Sendable {
  public let name: String?
  /// The avatar URL as written.
  public let picture: String?
  public let banner: String?
  /// The kind 0's `name` when it shows a `display_name` too (a row draws it as `@handle` beside the name), cut like the
  /// name; `nil` when it has none, or one that says the same as the name shown but for upper and lower case. Its custom
  /// emoji are not drawn.
  public let handle: String?
  /// The NIP-05 address, when it parses (`NIP05Address`); whether its server names this author is the resolvers' to
  /// say.
  public let nip05: NIP05Address?
  /// The profile names a lightning address (NIP-57): only then a row has a zap button.
  public let takesZaps: Bool
  /// The kind 0's custom emoji (NIP-30) that the name draws, by shortcode (`HomeEmojiText.drawn`): an event can tag
  /// thousands, and every picture that becomes ready is matched against them.
  public let emoji: [String: String]
  /// The pictures of the profile this one took the place of: each stands until the new one is there.
  public private(set) var formerPicture: String?
  public private(set) var formerBanner: String?

  public init(
    name: String?, picture: String?, banner: String? = nil, nip05: NIP05Address? = nil, emoji: [String: String] = [:],
    handle: String? = nil, takesZaps: Bool = false
  ) {
    // A name whose first character is past the cap leaves nothing: the short key shows, never a blank name.
    let name = Self.cut(name)
    self.name = name
    self.handle = Self.cut(handle).flatMap { $0.lowercased() == name?.lowercased() ? nil : $0 }
    self.picture = picture
    self.banner = banner
    self.nip05 = nip05
    self.takesZaps = takesZaps
    self.emoji = HomeEmojiText.drawn(in: name ?? "", emoji: emoji)
  }

  /// This profile in the place of `older`.
  func following(_ older: HomeProfile?) -> HomeProfile {
    guard let older else { return self }
    var profile = self
    profile.formerPicture = older.picture == picture ? older.formerPicture : older.picture
    profile.formerBanner = older.banner == banner ? older.formerBanner : older.banner
    return profile
  }

  /// A name as a line shows it: cut to the display name's cap, `nil` when nothing is left.
  private static func cut(_ name: String?) -> String? {
    name.map { NoteContent.displayName($0) }.flatMap { $0.isEmpty ? nil : $0 }
  }
}

/// One media item of a post (decision 0002, "Content-sized rows"): its URL and kind, and what its NIP-92 `imeta` entry
/// says of it. The box's size is `HomeMediaLayout`'s.
public struct HomeMedia: Hashable, Sendable {
  public let url: String
  public let isVideo: Bool
  /// Pixels from `imeta dim`, when the post gives both within `PictureSize.sides` (an event's numbers are untrusted:
  /// anything else is no `dim`).
  public let width: Int?
  public let height: Int?
  /// `imeta alt`, at most `maximumAltBytes` bytes of it; `nil` when empty or blank.
  public let alt: String?
  /// `imeta blurhash`, when it is one: what the box draws until the picture is there. It never sizes the box.
  public let blurhash: Blurhash?

  /// An `alt` drawn in the full-screen viewer, at most: an event's text is untrusted and may be any length.
  /// Some 2,000 letters of Japanese; the viewer scrolls it.
  public static let maximumAltBytes = 6_000

  public init(
    url: String, isVideo: Bool, width: Int? = nil, height: Int? = nil, alt: String? = nil, blurhash: Blurhash? = nil
  ) {
    let size = width.flatMap { width in height.flatMap { PictureSize(width: width, height: $0) } }
    self.url = url
    self.isVideo = isVideo
    self.width = size?.width
    self.height = size?.height
    self.alt = alt.flatMap(Self.cut)
    self.blurhash = blurhash
  }

  /// `alt`'s first `maximumAltBytes` bytes, ending at a scalar; `nil` when nothing but whitespace is left.
  static func cut(_ alt: String) -> String? {
    var bytes = 0
    var kept = String.UnicodeScalarView()
    for scalar in alt.unicodeScalars {
      bytes += UTF8.width(scalar)
      guard bytes <= maximumAltBytes else { break }
      kept.append(scalar)
    }
    let text = String(kept)
    return text.allSatisfy(\.isWhitespace) ? nil : text
  }
}

/// The stored note a card shows, or whose state a quote's small card or a repost's placeholder shows: never the event
/// embedded in a repost's content (it carries no checked signature).
public struct HomeRepostedNote: Hashable, Sendable {
  public let author: PublicKey
  /// The note's text; empty once its author deleted it, and for a kind the card does not draw.
  public let text: String
  public var profile: HomeProfile?
  /// Its author deleted the note (NIP-09): the card shows that, never the text. A quote card that drew the note shrinks
  /// to its small card, a declared change of the row's layout.
  public let isDeleted: Bool
  /// NIP-36: the card shows the cover (its reason, which may be empty) instead of the text, as the note's own row
  /// does.
  public let contentWarning: String?
  /// The stored event's kind. A card draws the kinds of `PostKinds.drawn`; any other shows as unsupported in the same
  /// card. A verified event is the one referenced (its id is its hash), so a reference that names another kind is the
  /// referencing event's error.
  public let kind: Int

  public init(
    author: PublicKey, text: String, profile: HomeProfile? = nil, isDeleted: Bool = false,
    contentWarning: String? = nil, kind: Int = 1
  ) {
    let drawn = !isDeleted && PostKinds.drawn.contains(kind)
    self.author = author
    self.text = drawn ? text : ""
    self.profile = profile
    self.isDeleted = isDeleted
    self.contentWarning = drawn ? contentWarning : nil
    self.kind = kind
  }

  /// The card draws a note of this kind.
  public var isSupported: Bool { PostKinds.drawn.contains(kind) }

  /// The card of a note its author deleted.
  public static func deleted(by author: PublicKey, profile: HomeProfile? = nil, kind: Int = 1) -> Self {
    Self(author: author, text: "", profile: profile, isDeleted: true, kind: kind)
  }
}

/// What is known of an article (NIP-23) beside what every post has: its text is the summary, its picture the one it
/// names. The article itself is Markdown, which the app does not draw.
public struct HomeArticle: Hashable, Sendable {
  /// The same for every version of it.
  public let address: EventCoordinate
  /// Nil when its author gave none.
  public let title: String?
}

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
  /// drawn and its author did not delete it; `nil` in every other state and for a repost's card (its body draws the note). The post has no
  /// card of its own (`HomePost.quote` still names its quote): a quote card draws its note's quote as one line, never
  /// looked up.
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

  /// The stored note, when the card shows one.
  public var note: HomeRepostedNote? {
    if case .note(let note) = state { return note }
    return nil
  }
}

/// A row of the home timeline: a note (text, or text with media placeholders) or a repost.
public struct HomePost: Hashable, Sendable, Identifiable {
  public enum Body: Hashable, Sendable {
    /// A note without media.
    case text
    /// A note with media, in content order: one box, or a grid for several (`HomeMediaLayout`).
    case media([HomeMedia])
    /// A repost of `target`, under a strip naming the reposter: `post` is the stored target, of a kind that is drawn and
    /// not deleted by its author, drawn as a full post with its own profile, resolver results and quote card (decision
    /// 0002, "Reposts"); `nil` until it is stored, and for every other state of `card` (the placeholder). Never the
    /// event embedded in the repost's content. What is drawn is never a repost, so the nesting is one level.
    indirect case repost(target: PostName?, targetAuthor: PublicKey?, post: HomePost?)
    /// What somebody did with the account's post, which `card` shows: only in a list of such rows (Mentions).
    case activity(HomeActivity)
  }

  public internal(set) var id: EventID
  /// The event's: one of `PostKinds.drawn`, or a repost's.
  public internal(set) var kind = 1
  public let author: PublicKey
  public let createdAt: Int64
  /// The content without its media URLs (they become boxes) and the reference that became the quote card, as written;
  /// empty for a repost. Never changes.
  public let text: String
  /// `text` as the row draws it: links shortened, people and notes named, hashtags and emoji set apart.
  public let runs: [HomeTextRun]
  /// The people the text names, each once, `maximumMentions` at most, and the names of those whose profile is stored
  /// (empty: a profile without a name). A name that arrives changes the text, so it is part of the row's layout.
  public let mentions: [PublicKey]
  public var mentionNames: [PublicKey: String] = [:]
  /// NIP-70: its author wants nobody else to spread it, so it cannot be reposted.
  public internal(set) var isProtected = false
  /// NIP-36: the text and media are covered by a fixed-height cover (its reason, which may be empty).
  public let contentWarning: String?
  /// The user revealed what the content warning covers, in this row of this list (a tap, one way).
  public var isRevealed = false
  /// How the mutes, and what looks like spam, show in the row.
  public var mute = HomeMute.none
  public var body: Body
  /// The first link that is not media: a fixed-height preview card (not fetched yet).
  public let link: String?
  /// A quoted note or article (`q` tag, or the first `nostr:` address of one in the text): a card sized to it.
  public let quote: PostName?
  /// The author's stored profile; `nil` until one is stored (the name line shows the short key, same height).
  public var profile: HomeProfile?
  /// The post's custom emoji (NIP-30) that the text draws, by shortcode (`HomeEmojiText.drawn`): `:shortcode:` in the
  /// text draws as a picture the size of a glyph.
  public let emoji: [String: String]
  /// What the resolvers brought for the row (decision 0002, "Resolvers"): content only, never a height.
  public var resolved = HomeResolved()
  /// The card of the quoted note (a note) or the reposted note (a repost), with its hints and state; `nil` when the
  /// post has none. A repost's `body` carries the note as a full post once it is a stored kind 1 not deleted, a quote's
  /// card its `post`.
  public var card: HomeCardNote?
  /// What a reply answers; `nil` for any other post, and in a quote card.
  public var answered: HomeAnswered?
  /// What an article has beside a post's parts; `nil` for any other post.
  public internal(set) var article: HomeArticle?
  /// The row of a profile's pinned post (`HomeMaterializer.pinRow`): how many more are pinned; `nil` for a post.
  public var morePins: Int?
  /// A row of Mentions with everybody who reacted to a post, or reposted it, in a row: the post is the newest of them,
  /// under the row's id. `nil` for any other post.
  public internal(set) var crowd: HomeActivityCrowd?

  public var order: HomeOrder { crowd?.place ?? HomeOrder(createdAt: createdAt, id: id) }

  public init(
    id: EventID, author: PublicKey, createdAt: Int64, text: String, contentWarning: String? = nil, body: Body = .text,
    link: String? = nil, quote: PostName? = nil, profile: HomeProfile? = nil, emoji: [String: String] = [:],
    card: HomeCardNote? = nil, runs: [HomeTextRun]? = nil
  ) {
    let runs = runs ?? HomeTextRun.runs(of: NoteContent(text, context: ContentContext(emoji: emoji)))
    self.id = id
    self.author = author
    self.createdAt = createdAt
    self.text = text
    self.runs = runs
    mentions = Self.mentions(in: runs)
    self.contentWarning = contentWarning
    self.body = body
    self.link = link
    self.quote = quote
    self.profile = profile
    self.emoji = HomeEmojiText.drawn(in: text, emoji: emoji)
    self.card = card
  }

  /// A post of `PostKinds.drawn` or a repost; `nil` for any other kind.
  public init?(event: Event) {
    switch event.kind {
    case _ where event.isDrawnAsPost:
      let parsed = HomeText(event: event)
      self.init(
        id: event.id, author: event.pubkey, createdAt: event.createdAt, text: parsed.text,
        contentWarning: event.contentWarning.map { $0.reason ?? "" },
        body: parsed.media.isEmpty ? .text : .media(parsed.media), link: parsed.link, quote: parsed.quote,
        emoji: event.customEmojiByShortcode.mapValues(\.imageURL),
        card: parsed.quote.map { HomeCardNote(name: $0, hints: parsed.quoteHints) }, runs: parsed.runs)
      kind = event.kind
      isProtected = event.isProtected
      article = event.articleAddress.map { HomeArticle(address: $0, title: ArticleFacts(event: event)?.title) }
      answered = HomeAnswered(by: event)
    case 6, 16:
      let repost = Repost(event: event)
      let card = repost?.post.map { name in
        HomeCardNote(
          name: name,
          hints: NoteHints(
            explicit: repost?.target?.relay.map { [$0] } ?? [],
            author: name.address?.pubkey ?? repost?.targetAuthor ?? repost?.target?.author, referencing: [event.id]))
      }
      self.init(
        id: event.id, author: event.pubkey, createdAt: event.createdAt, text: "",
        body: .repost(target: repost?.post, targetAuthor: repost?.targetAuthor, post: nil), card: card)
      kind = event.kind
    default:
      return nil
    }
  }

  /// What opens its page: an article's address, which its next version has too.
  public var name: PostName { article.map { .address($0.address) } ?? .id(id) }

  /// It says something in words: an article, whatever its author wrote about it, has the line that says what it is.
  public var hasWords: Bool { !runs.isEmpty || article != nil }

  /// The repost's target, when the post is a repost.
  public var repostTarget: PostName? {
    if case .repost(let target, _, _) = body { return target }
    return nil
  }

  /// The stored target a repost draws as a full post; `nil` for a note, and for a repost showing its placeholder.
  public var repostedPost: HomePost? {
    if case .repost(_, _, let post) = body { return post }
    return nil
  }

  /// The quoted note a quote card draws (`HomeCardNote.post`); `nil` for a repost and while the card has none.
  public var quotedPost: HomePost? { card?.post }

  /// Applies `change` to this post, to the post its repost draws and to the notes their quote cards and their reply lines
  /// draw (each rule of a resolve reaches all of them, keyed by what each shows); whether any changed.
  mutating func updatingShown(_ change: (inout HomePost) -> Void) -> Bool {
    let before = self
    applyingShown(change)
    return self != before
  }

  private mutating func applyingShown(_ change: (inout HomePost) -> Void) {
    change(&self)
    if var quoted = card?.post {
      change(&quoted)
      card?.post = quoted
    }
    if var line = answered?.card.post {
      change(&line)
      answered?.card.post = line
    }
    if case .repost(let target, let targetAuthor, var post?) = body {
      post.applyingShown(change)
      body = .repost(target: target, targetAuthor: targetAuthor, post: post)
    }
  }
}
