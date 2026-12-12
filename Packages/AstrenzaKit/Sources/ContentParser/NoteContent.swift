import NostrKit

/// The caps that keep a parse, and the row laid out from it, bounded whatever an event holds (decision 0002, "Content
/// parser"). Lengths are UTF-8 bytes.
public struct ContentLimits: Hashable, Sendable {
  /// Content parsed for parts; the rest is one text part.
  public var contentBytes: Int
  /// Parts other than text; past it, the rest is one text part.
  public var tokens: Int
  /// A run of URL characters longer than this is no URL: it stays text.
  public var urlBytes: Int
  /// A `nostr:` URI (every scheme prefix included) longer than this is no reference.
  public var referenceBytes: Int
  /// A hashtag (the `#` included) longer than this stays text.
  public var hashtagBytes: Int
  /// Emoji drawn in one text, and different emoji drawn in one text.
  public var emojiDrawn: Int
  public var emojiDistinct: Int
  /// The display text cuts a run with no break opportunity longer than this.
  public var unbrokenBytes: Int
  /// A display name is cut to this.
  public var nameBytes: Int
  /// Relay hints the `p` and `q` tags add to one key, event or address, each once.
  public var relayHints: Int

  public init(
    contentBytes: Int = 16_384, tokens: Int = 500, urlBytes: Int = 2_048, referenceBytes: Int = 2_048,
    hashtagBytes: Int = 256, emojiDrawn: Int = 50, emojiDistinct: Int = 20, unbrokenBytes: Int = 4_096,
    nameBytes: Int = 256, relayHints: Int = 3
  ) {
    self.contentBytes = contentBytes
    self.tokens = tokens
    self.urlBytes = urlBytes
    self.referenceBytes = referenceBytes
    self.hashtagBytes = hashtagBytes
    self.emojiDrawn = emojiDrawn
    self.emojiDistinct = emojiDistinct
    self.unbrokenBytes = unbrokenBytes
    self.nameBytes = nameBytes
    self.relayHints = relayHints
  }

  public static let standard = ContentLimits()
}

/// What the event says that classifying its content needs. Every part comes from the content alone: tags only add to
/// what a part says (an `imeta` entry, a relay hint, an emoji picture), and a tag whose URI the text does not hold
/// adds no part.
public struct ContentContext: Sendable {
  /// NIP-92 `imeta` entries; the first one for a URL (compared by bytes) wins.
  public var attachments: [MediaAttachment]
  /// NIP-30 custom emoji: shortcode to picture URL.
  public var emoji: [String: String]
  /// NIP-18 `q` tags: a reference to the same event or address gets the relay hint, and the first quoted event becomes
  /// the quote card, also when the text does not name it (owner decision 2026-12-12). A `q` tag adds no part.
  public var quotes: [QuoteReference]
  /// `p` tags, with their relay hint: a reference to the same key gets the hint. A `p` tag adds no part.
  public var mentions: [ProfilePointer]
  /// An attachment whose URL the text does not hold still gets a media box (a received event). A draft sets it off:
  /// an upload removed from the text is not posted.
  public var boxesAttachmentsWithoutURL: Bool

  public init(
    attachments: [MediaAttachment] = [], emoji: [String: String] = [:], quotes: [QuoteReference] = [],
    mentions: [ProfilePointer] = [], boxesAttachmentsWithoutURL: Bool = true
  ) {
    self.attachments = attachments
    self.emoji = emoji
    self.quotes = quotes
    self.mentions = mentions
    self.boxesAttachmentsWithoutURL = boxesAttachmentsWithoutURL
  }

  public init(event: Event) {
    self.init(
      attachments: event.mediaAttachments, emoji: event.customEmojiByShortcode.mapValues(\.imageURL),
      quotes: event.quotes, mentions: event.tags.compactMap(Self.mention))
  }

  /// `["p", <pubkey>, <relay>]`; nil for any other tag or an unreadable key.
  static func mention(_ tag: Tag) -> ProfilePointer? {
    guard tag.name == "p", let key = tag.value.flatMap(PublicKey.init(hex:)) else { return nil }
    return ProfilePointer(pubkey: key, relays: tag[2].map { $0.isEmpty ? [] : [$0] } ?? [])
  }
}

/// The relay hints the event's `p` and `q` tags give, by key, event and address, read once per parse: each once
/// (compared by bytes) and at most `relayHints` for one, so a note that repeats tags stays linear.
struct ReferenceHints {
  private var profiles: [PublicKey: Hints] = [:]
  private var events: [EventID: Hints] = [:]
  private var addresses: [EventCoordinate: Hints] = [:]

  private struct Hints {
    var relays: [String] = []
    var seen = Set<[UInt8]>()

    mutating func add(_ relay: String, cap: Int) {
      guard relays.count < cap, seen.insert(Array(relay.utf8)).inserted else { return }
      relays.append(relay)
    }
  }

  init(_ context: ContentContext, limits: ContentLimits) {
    let cap = limits.relayHints
    for mention in context.mentions {
      for relay in mention.relays { profiles[mention.pubkey, default: Hints()].add(relay, cap: cap) }
    }
    for quote in context.quotes {
      switch quote {
      case .event(let id, let relay?, _): events[id, default: Hints()].add(relay, cap: cap)
      case .address(let coordinate, let relay?): addresses[coordinate, default: Hints()].add(relay, cap: cap)
      default: break
      }
    }
  }

  /// The entity's own hints, then the tags' hints for the same key, event or address, each once (compared by bytes).
  func relays(for entity: NIP19Entity) -> [String] {
    let (own, tagged): ([String], [String]) =
      switch entity {
      case .npub(let key): ([], profiles[key]?.relays ?? [])
      case .nprofile(let pointer): (pointer.relays, profiles[pointer.pubkey]?.relays ?? [])
      case .note(let id): ([], events[id]?.relays ?? [])
      case .nevent(let pointer): (pointer.relays, events[pointer.id]?.relays ?? [])
      case .naddr(let pointer): (pointer.relays, addresses[pointer.coordinate]?.relays ?? [])
      }
    var seen = Set<[UInt8]>()
    return (own + tagged).filter { seen.insert(Array($0.utf8)).inserted }
  }
}

/// A web URL in the content, classified.
public struct WebLink: Hashable, Sendable {
  public enum Class: Hashable, Sendable {
    case image
    case video
    /// Any other page.
    case link
  }

  /// The URL as written, after its trailing punctuation was left out.
  public let url: String
  public let kind: Class
  /// The `imeta` entry for the URL, when the event has one.
  public let attachment: MediaAttachment?
  /// A media URL seen earlier in the content: it gets no second box.
  public let isRepeat: Bool
  /// The first link that is not media: it becomes the link card.
  public let isCard: Bool

  public var isMedia: Bool { kind != .link }
}

/// A NIP-21 `nostr:` URI in the content.
public struct NostrReference: Hashable, Sendable {
  public let entity: NIP19Entity
  /// The entity's relay hints, then those the event's `p` or `q` tag for it adds.
  public let relays: [String]
  /// The note or nevent that became the quote card.
  public let isQuoteCard: Bool
}

/// A hashtag: `#` or `＃` and its name.
public struct Hashtag: Hashable, Sendable {
  /// As written, without the `#`.
  public let name: String

  /// The `t` tag value: lowercased (NIP-24).
  public var tagValue: String { name.lowercased() }
}

/// One part of a note's content, with its range in the original text.
public struct ContentPart: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case text
    case url(WebLink)
    case reference(NostrReference)
    case hashtag(Hashtag)
    /// A shortcode the event's `emoji` tags name, within the drawn caps.
    case emoji(shortcode: String, url: String)
  }

  /// In the parsed text, on character boundaries (`String.Index`; `NoteContent.utf16Ranges()` for attributed text).
  public let range: Range<String.Index>
  public var kind: Kind
}

/// A note's content split once into ordered parts (decision 0002, "Content parser"): text, web URLs, `nostr:`
/// references, hashtags and custom emoji. The parts cover the text exactly, in order, without overlap. Pure and
/// deterministic; bounded by `ContentLimits`.
public struct NoteContent: Hashable, Sendable {
  public let text: String
  public let parts: [ContentPart]
  /// Media boxes for `imeta` entries whose URL the parsed text does not hold, after the text's, in tag order.
  public let attachedMedia: [WebLink]
  /// The quote card's note: the first quoted event of the `q` tags, else the first `note` or `nevent` reference.
  public let quote: EventID?
  /// Every part was looked for; false when a cap left the rest as one text part.
  public let isComplete: Bool
  public let limits: ContentLimits

  public init(_ text: String, context: ContentContext = ContentContext(), limits: ContentLimits = .standard) {
    var scanner = ContentScanner(text: text, context: context, limits: limits)
    scanner.scan()
    var parts = scanner.parts
    let quoted = context.quotes.lazy.compactMap { quote -> EventID? in
      if case .event(let id, _, _) = quote { return id }
      return nil
    }.first
    let quote = quoted ?? parts.lazy.compactMap { Self.quotable($0.kind) }.first
    if let quote, let index = parts.firstIndex(where: { Self.quotable($0.kind) == quote }),
      case .reference(let reference) = parts[index].kind
    {
      parts[index].kind = .reference(
        NostrReference(entity: reference.entity, relays: reference.relays, isQuoteCard: true))
    }
    self.text = text
    self.parts = parts
    self.quote = quote
    self.limits = limits
    isComplete = scanner.isComplete
    attachedMedia =
      context.boxesAttachmentsWithoutURL ? scanner.unseenAttachments(context.attachments) : []
  }

  public init(event: Event, limits: ContentLimits = .standard) {
    self.init(event.content, context: ContentContext(event: event), limits: limits)
  }

  private static func quotable(_ kind: ContentPart.Kind) -> EventID? {
    guard case .reference(let reference) = kind else { return nil }
    switch reference.entity {
    case .note(let id): return id
    case .nevent(let pointer): return pointer.id
    default: return nil
    }
  }

  /// The media boxes in content order, each URL once: the text's, then `attachedMedia`.
  public var media: [WebLink] {
    parts.compactMap { part -> WebLink? in
      guard case .url(let link) = part.kind, link.isMedia, !link.isRepeat else { return nil }
      return link
    } + attachedMedia
  }

  /// The link card's URL.
  public var link: String? {
    parts.lazy.compactMap { part -> String? in
      guard case .url(let link) = part.kind, link.isCard else { return nil }
      return link.url
    }.first
  }

  /// The derived attributes a timeline predicate reads (decision 0005): what the row shows, so a filter and the row
  /// never disagree. A repost's come from its stored target's content, not the kind 6 content.
  public var hasMedia: Bool { !media.isEmpty }
  public var hasLink: Bool { link != nil }
  public var hasQuote: Bool { quote != nil }

  /// The text of a part.
  public subscript(part: ContentPart) -> Substring { text[part.range] }

  /// Each part's range in UTF-16 code units, as attributed text counts them.
  public func utf16Ranges() -> [Range<Int>] {
    var offset = 0
    var position = text.startIndex
    return parts.map { part in
      let lower = offset + text.utf16.distance(from: position, to: part.range.lowerBound)
      let upper = lower + text.utf16.distance(from: part.range.lowerBound, to: part.range.upperBound)
      offset = upper
      position = part.range.upperBound
      return lower..<upper
    }
  }
}
