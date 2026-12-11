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
    self.name = name
    self.picture = picture
    self.banner = banner
    self.nip05 = nip05
    self.emoji = HomeEmojiText.drawn(in: name ?? "", emoji: emoji)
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

/// The parts of a note's content the row lays out: the text without media URLs, the media boxes, the first other
/// link, and the quoted note.
struct HomeText {
  static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic"]
  static let videoExtensions: Set<String> = ["mp4", "mov", "webm", "m4v", "m3u8"]

  var text = ""
  var media: [HomeMedia] = []
  var link: String?
  var quote: EventID?

  init(event: Event) {
    var seen = Set<String>()
    text = event.content.split(separator: "\n", omittingEmptySubsequences: false)
      .map { keptWords(of: $0, event: event, seen: &seen) }
      .joined(separator: "\n").trimmingWhitespace()
    for attachment in event.mediaAttachments where seen.insert(attachment.url).inserted && Self.isWebURL(attachment.url)
    {
      media.append(
        Self.media(attachment.url, attachment: attachment, isVideo: Self.isVideo(attachment.url, attachment)))
    }
    quote =
      event.quotes.lazy.compactMap { quote -> EventID? in
        if case .event(let id, _, _) = quote { return id }
        return nil
      }.first
    if quote == nil {
      quote =
        NostrURI.references(in: event.content).lazy.compactMap { reference -> EventID? in
          switch reference.entity {
          case .note(let id): id
          case .nevent(let pointer): pointer.id
          default: nil
          }
        }.first
    }
  }

  /// The line without its media URLs, which become boxes (each URL once); the first other link is kept as the link.
  private mutating func keptWords(of line: Substring, event: Event, seen: inout Set<String>) -> String {
    var words: [Substring] = []
    for word in line.split(separator: " ", omittingEmptySubsequences: false) {
      let token = String(word)
      if Self.isWebURL(token), let media = Self.media(token, event: event) {
        if seen.insert(token).inserted { self.media.append(media) }
        continue
      }
      if Self.isWebURL(token), link == nil { link = token }
      words.append(word)
    }
    return words.joined(separator: " ")
  }

  static func isWebURL(_ token: String) -> Bool {
    token.hasPrefix("https://") || token.hasPrefix("http://")
  }

  /// A media box for a URL with an `imeta` entry or a media file extension; `nil` for any other link.
  static func media(_ url: String, event: Event) -> HomeMedia? {
    let attachment = event.mediaAttachment(for: url)
    let mime = attachment?.mimeType ?? ""
    let isMedia =
      attachment != nil || mime.hasPrefix("image/") || mime.hasPrefix("video/")
      || imageExtensions.contains(pathExtension(url)) || videoExtensions.contains(pathExtension(url))
    guard isMedia else { return nil }
    return media(url, attachment: attachment, isVideo: isVideo(url, attachment))
  }

  static func media(_ url: String, attachment: MediaAttachment?, isVideo: Bool) -> HomeMedia {
    let dimensions = attachment?.dimensions.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
    return HomeMedia(url: url, isVideo: isVideo, width: dimensions?.width, height: dimensions?.height)
  }

  static func isVideo(_ url: String, _ attachment: MediaAttachment?) -> Bool {
    if let mime = attachment?.mimeType, !mime.isEmpty { return mime.hasPrefix("video/") }
    return videoExtensions.contains(pathExtension(url))
  }

  /// The lowercased extension of the URL's path (before any query or fragment).
  static func pathExtension(_ url: String) -> String {
    let path = url.split(separator: "?", maxSplits: 1).first.map { $0.split(separator: "#", maxSplits: 1) }?.first
    guard let path, let dot = path.lastIndex(of: "."), !path[dot...].contains("/") else { return "" }
    return path[path.index(after: dot)...].lowercased()
  }
}

extension String {
  fileprivate func trimmingWhitespace() -> String {
    let scalars = unicodeScalars
    let isSpace: (Unicode.Scalar) -> Bool = { $0.properties.isWhitespace }
    guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) })
    else { return "" }
    return String(scalars[first...last])
  }
}
