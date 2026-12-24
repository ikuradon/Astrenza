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
/// and the NIP-05 address its badge verifies. The banner is kept for the profile screen. Every part has a reserved box
/// in the row (decision 0002, "Resolvers"): the avatar, the name line with its badge slot, emoji the size of a line.
public struct HomeProfile: Hashable, Sendable {
  public let name: String?
  /// The avatar URL as written.
  public let picture: String?
  public let banner: String?
  /// The kind 0's `name` when it shows a `display_name` too (a quote card's author line draws it as `@handle` beside the
  /// name), cut like the name; `nil` when it has none, or the same as the name shown. Its custom emoji are not drawn.
  public let handle: String?
  /// The NIP-05 address, when it parses (`NIP05Address`); the badge shows once it is verified for this author.
  public let nip05: NIP05Address?
  /// The kind 0's custom emoji (NIP-30) that the name draws, by shortcode (`HomeEmojiText.drawn`): an event can tag
  /// thousands, and every picture that becomes ready is matched against them.
  public let emoji: [String: String]

  public init(
    name: String?, picture: String?, banner: String? = nil, nip05: NIP05Address? = nil, emoji: [String: String] = [:],
    handle: String? = nil
  ) {
    // A name whose first character is past the cap leaves nothing: the short key shows, never a blank name.
    self.name = Self.cut(name)
    let handle = Self.cut(handle)
    self.handle = handle == self.name ? nil : handle
    self.picture = picture
    self.banner = banner
    self.nip05 = nip05
    self.emoji = HomeEmojiText.drawn(in: self.name ?? "", emoji: emoji)
  }

  public init(_ metadata: ProfileMetadata, emoji: [String: String] = [:]) {
    self.init(
      name: metadata.shownName, picture: metadata.picture, banner: metadata.banner,
      nip05: metadata.nip05.flatMap(NIP05Address.init), emoji: emoji,
      handle: metadata.displayName == nil ? nil : metadata.name)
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
  public static let maximumAltBytes = 1_000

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
  /// The stored event's kind. A card draws the text of a kind 1 only; any other kind shows as unsupported in the same
  /// card. A verified event is the one referenced (its id is its hash), so a reference that names another kind is the
  /// referencing event's error.
  public let kind: Int

  public init(
    author: PublicKey, text: String, profile: HomeProfile? = nil, isDeleted: Bool = false,
    contentWarning: String? = nil, kind: Int = 1
  ) {
    let drawn = !isDeleted && kind == 1
    self.author = author
    self.text = drawn ? text : ""
    self.profile = profile
    self.isDeleted = isDeleted
    self.contentWarning = drawn ? contentWarning : nil
    self.kind = kind
  }

  /// The card draws the note's text (or its cover): a kind 1 its author did not delete.
  public var isSupported: Bool { kind == 1 }

  /// The card of a note its author deleted.
  public static func deleted(by author: PublicKey, profile: HomeProfile? = nil, kind: Int = 1) -> Self {
    Self(author: author, text: "", profile: profile, isDeleted: true, kind: kind)
  }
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

  /// The note the card shows.
  public let id: EventID
  /// Where it may be found: what this post says about it.
  public let hints: NoteHints
  public var state: State
  /// The user revealed the content warning of the quoted note in this row of this list (a tap, one way).
  public var revealed = false
  /// The note was muted while the card drew it: the card keeps its box, with "Muted" in place of the note, until the
  /// next pull to refresh.
  public var isDimmed = false
  private var quoted: QuotedPost?

  public init(id: EventID, hints: NoteHints = NoteHints(), state: State = .loading) {
    self.id = id
    self.hints = hints
    self.state = state
  }

  /// A quote card's stored note as a post, with its author's profile and its resolver results, when it is a kind 1 its
  /// author did not delete; `nil` in every other state and for a repost's card (its body draws the note). The post has no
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
    /// A repost (kind 6) of `target`, under a strip naming the reposter: `post` is the stored target, a kind 1 its
    /// author did not delete, drawn as a full post with its own profile, resolver results and quote card (decision
    /// 0002, "Reposts"); `nil` until it is stored, and for every other state of `card` (the placeholder). Never the
    /// event embedded in the repost's content. A kind 1 is never a repost, so the nesting is one level.
    indirect case repost(target: EventID?, targetAuthor: PublicKey?, post: HomePost?)
    /// What somebody did with the account's post, which `card` shows: only in a list of such rows (Mentions).
    case activity(HomeActivity)
  }

  public let id: EventID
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
  /// NIP-36: the text and media are covered by a fixed-height cover (its reason, which may be empty).
  public let contentWarning: String?
  /// The user revealed what the content warning covers, in this row of this list (a tap, one way).
  public var isRevealed = false
  /// How the mutes, and what looks like spam, show in the row.
  public var mute = HomeMute.none
  public var body: Body
  /// The first link that is not media: a fixed-height preview card (not fetched yet).
  public let link: String?
  /// A quoted note (`q` tag, or the first `nostr:note`/`nevent` in the text): a card sized to the note.
  public let quote: EventID?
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
  /// The row of a profile's pinned post (`HomeMaterializer.pinRow`): how many more are pinned; `nil` for a post.
  public var morePins: Int?

  public var order: HomeOrder { HomeOrder(createdAt: createdAt, id: id) }

  public init(
    id: EventID, author: PublicKey, createdAt: Int64, text: String, contentWarning: String? = nil, body: Body = .text,
    link: String? = nil, quote: EventID? = nil, profile: HomeProfile? = nil, emoji: [String: String] = [:],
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

  /// The row of a kind 1 or kind 6 event; `nil` for any other kind.
  public init?(event: Event) {
    switch event.kind {
    case 1:
      let parsed = HomeText(event: event)
      self.init(
        id: event.id, author: event.pubkey, createdAt: event.createdAt, text: parsed.text,
        contentWarning: event.contentWarning.map { $0.reason ?? "" },
        body: parsed.media.isEmpty ? .text : .media(parsed.media), link: parsed.link, quote: parsed.quote,
        emoji: event.customEmojiByShortcode.mapValues(\.imageURL),
        card: parsed.quote.map { HomeCardNote(id: $0, hints: parsed.quoteHints) }, runs: parsed.runs)
    case 6:
      let repost = Repost(event: event)
      let card = repost?.target.map { target in
        HomeCardNote(
          id: target.id,
          hints: NoteHints(
            explicit: target.relay.map { [$0] } ?? [], author: repost?.targetAuthor ?? target.author,
            referencing: [event.id]))
      }
      self.init(
        id: event.id, author: event.pubkey, createdAt: event.createdAt, text: "",
        body: .repost(target: repost?.target?.id, targetAuthor: repost?.targetAuthor, post: nil), card: card)
    default:
      return nil
    }
  }

  /// The repost's target, when the post is a repost.
  public var repostTarget: EventID? {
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

  /// Applies `change` to this post, to the post its repost draws and to the notes their quote cards draw (each rule of
  /// a resolve reaches all of them, keyed by what each shows); whether any changed.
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
    if case .repost(let target, let targetAuthor, var post?) = body {
      post.applyingShown(change)
      body = .repost(target: target, targetAuthor: targetAuthor, post: post)
    }
  }
}

/// The parts of a note's content the row lays out, from the shared parse (`NoteContent`): the text and its runs, the
/// media boxes, the link card's URL and the quoted note.
struct HomeText {
  let text: String
  let runs: [HomeTextRun]
  let media: [HomeMedia]
  let link: String?
  let quote: EventID?
  /// Where the quoted note may be found: the quote card's reference's relays (its `nevent` relays, then the `q` tags'
  /// for it) and author, then the `q` tags' for the quoted id; the note itself references it.
  let quoteHints: NoteHints

  init(event: Event) {
    let content = NoteContent(event: event)
    text = content.displayText
    runs = HomeTextRun.runs(of: content)
    media = content.media.map(HomeMedia.init)
    link = content.link
    quote = content.quote
    var hints = NoteHints(referencing: [event.id])
    if let quote = content.quote {
      for part in content.parts {
        guard case .reference(let reference) = part.kind, reference.isQuoteCard else { continue }
        hints.add(explicit: reference.relays)
        if case .nevent(let pointer) = reference.entity { hints.author = pointer.author }
        break
      }
      for case .event(let id, let relay, let author) in event.quotes where id == quote {
        hints.add(explicit: relay.map { [$0] } ?? [])
        hints.author = hints.author ?? author
      }
    }
    quoteHints = hints
  }
}

extension HomeMedia {
  /// An item with the `imeta dim`, `alt` and `blurhash` of its URL.
  init(_ link: WebLink) {
    let dimensions = link.attachment?.dimensions
    self.init(
      url: link.url, isVideo: link.kind == .video, width: dimensions?.width, height: dimensions?.height,
      alt: link.attachment?.alt, blurhash: link.attachment?.blurhash.flatMap(Blurhash.init))
  }
}
