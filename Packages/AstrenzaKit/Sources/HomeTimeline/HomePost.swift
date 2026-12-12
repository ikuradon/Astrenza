import ContentParser
import NostrKit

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
  /// The NIP-05 address, when it parses (`NIP05Address`); the badge shows once it is verified for this author.
  public let nip05: NIP05Address?
  /// The kind 0's custom emoji (NIP-30) that the name draws, by shortcode (`HomeEmojiText.drawn`): an event can tag
  /// thousands, and every picture that becomes ready is matched against them.
  public let emoji: [String: String]

  public init(
    name: String?, picture: String?, banner: String? = nil, nip05: NIP05Address? = nil, emoji: [String: String] = [:]
  ) {
    // A name whose first character is past the cap leaves nothing: the short key shows, never a blank name.
    self.name = name.map { NoteContent.displayName($0) }.flatMap { $0.isEmpty ? nil : $0 }
    self.picture = picture
    self.banner = banner
    self.nip05 = nip05
    self.emoji = HomeEmojiText.drawn(in: self.name ?? "", emoji: emoji)
  }

  public init(_ metadata: ProfileMetadata, emoji: [String: String] = [:]) {
    self.init(
      name: metadata.shownName, picture: metadata.picture, banner: metadata.banner,
      nip05: metadata.nip05.flatMap(NIP05Address.init), emoji: emoji)
  }
}

/// One media box of a post, sized before anything loads (decision 0002, M2b-6b layout policy): from the NIP-92 `imeta`
/// `dim` of its URL, else a fixed aspect by kind.
public struct HomeMedia: Hashable, Sendable {
  public let url: String
  public let isVideo: Bool
  /// Pixels from `imeta dim`, when the post gives them.
  public let width: Int?
  public let height: Int?

  public init(url: String, isVideo: Bool, width: Int? = nil, height: Int? = nil) {
    self.url = url
    self.isVideo = isVideo
    self.width = width
    self.height = height
  }
}

/// The note a repost (kind 6) shows in its fixed card: the stored target, never the event embedded in the repost's
/// content (it carries no checked signature).
public struct HomeRepostedNote: Hashable, Sendable {
  public let author: PublicKey
  /// The note's text; empty once its author deleted it.
  public let text: String
  public var profile: HomeProfile?
  /// Its author deleted the note (NIP-09): the card keeps its size and shows that, never the text.
  public let isDeleted: Bool
  /// NIP-36: the card shows the cover (its reason, which may be empty) instead of the text, as the note's own row
  /// does.
  public let contentWarning: String?

  public init(
    author: PublicKey, text: String, profile: HomeProfile? = nil, isDeleted: Bool = false,
    contentWarning: String? = nil
  ) {
    self.author = author
    self.text = isDeleted ? "" : text
    self.profile = profile
    self.isDeleted = isDeleted
    self.contentWarning = isDeleted ? nil : contentWarning
  }

  /// The card of a note its author deleted.
  public static func deleted(by author: PublicKey, profile: HomeProfile? = nil) -> Self {
    Self(author: author, text: "", profile: profile, isDeleted: true)
  }
}

/// A row of the home timeline: a note (text, or text with media placeholders) or a repost.
public struct HomePost: Hashable, Sendable, Identifiable {
  public enum Body: Hashable, Sendable {
    /// A note without media.
    case text
    /// A note with media: placeholder boxes in content order (one box, or a fixed grid for several).
    case media([HomeMedia])
    /// A repost (kind 6) of `target`, shown in a fixed card: its stored note, or a placeholder until it is stored.
    case repost(target: EventID?, targetAuthor: PublicKey?, note: HomeRepostedNote?)
  }

  public let id: EventID
  public let author: PublicKey
  public let createdAt: Int64
  /// The content without its media URLs (they become boxes); empty for a repost. Never changes: the row measures it
  /// once.
  public let text: String
  /// NIP-36: the text and media are covered by a fixed-height cover (its reason, which may be empty).
  public let contentWarning: String?
  public var body: Body
  /// The first link that is not media: a fixed-height preview card (not fetched yet).
  public let link: String?
  /// A quoted note (`q` tag, or the first `nostr:note`/`nevent` in the text): a fixed-height card.
  public let quote: EventID?
  /// The author's stored profile; `nil` until one is stored (the name line shows the short key, same height).
  public var profile: HomeProfile?
  /// The post's custom emoji (NIP-30) that the text draws, by shortcode (`HomeEmojiText.drawn`): `:shortcode:` in the
  /// text draws as a picture the size of a glyph.
  public let emoji: [String: String]
  /// What the resolvers brought for the row (decision 0002, "Resolvers"): content only, never a height.
  public var resolved = HomeResolved()

  public var order: HomeOrder { HomeOrder(createdAt: createdAt, id: id) }

  public init(
    id: EventID, author: PublicKey, createdAt: Int64, text: String, contentWarning: String? = nil, body: Body = .text,
    link: String? = nil, quote: EventID? = nil, profile: HomeProfile? = nil, emoji: [String: String] = [:]
  ) {
    self.id = id
    self.author = author
    self.createdAt = createdAt
    self.text = text
    self.contentWarning = contentWarning
    self.body = body
    self.link = link
    self.quote = quote
    self.profile = profile
    self.emoji = HomeEmojiText.drawn(in: text, emoji: emoji)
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
        emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
    case 6:
      let repost = Repost(event: event)
      self.init(
        id: event.id, author: event.pubkey, createdAt: event.createdAt, text: "",
        body: .repost(target: repost?.target?.id, targetAuthor: repost?.targetAuthor, note: nil))
    default:
      return nil
    }
  }

  /// The repost's target, when the post is a repost.
  public var repostTarget: EventID? {
    if case .repost(let target, _, _) = body { return target }
    return nil
  }
}

/// The parts of a note's content the row lays out, from the shared parse (`NoteContent`): the text without media
/// URLs, the media boxes, the link card's URL and the quoted note.
struct HomeText {
  let text: String
  let media: [HomeMedia]
  let link: String?
  let quote: EventID?

  init(event: Event) {
    let content = NoteContent(event: event)
    text = content.displayText
    media = content.media.map(HomeMedia.init)
    link = content.link
    quote = content.quote
  }
}

extension HomeMedia {
  /// A box sized from the `imeta dim` of its URL, when both sides are positive.
  init(_ link: WebLink) {
    let dimensions = link.attachment?.dimensions.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
    self.init(url: link.url, isVideo: link.kind == .video, width: dimensions?.width, height: dimensions?.height)
  }
}
