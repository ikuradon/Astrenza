/// Stable identifier of a timeline row (event or gap). The probe marker registers rows by this id.
public struct TimelineRowID: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = rawValue
  }

  public var description: String { rawValue }

  public static func < (lhs: TimelineRowID, rhs: TimelineRowID) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// A synthetic author. `shortNpub` is shown until the profile (kind 0) resolves.
public struct SyntheticAuthor: Hashable, Sendable {
  public let id: Int
  public let shortNpub: String
  public let displayName: String
  public let hasNIP05: Bool

  public init(id: Int, shortNpub: String, displayName: String, hasNIP05: Bool) {
    self.id = id
    self.shortNpub = shortNpub
    self.displayName = displayName
    self.hasNIP05 = hasNIP05
  }
}

/// One inline piece of a text body.
public enum BodySegment: Hashable, Sendable {
  case text(String)
  /// NIP-30 custom emoji, drawn in a fixed box sized to the line height.
  case customEmoji(shortcode: String)
  /// Inline `nostr:npub`/`nprofile` mention of an author.
  case mention(SyntheticAuthor)
  /// Inline `nostr:note`/`nevent`/`naddr` reference beyond the first (the first becomes a quote card).
  case noteLink(String)
}

/// Text body of a note. `isLong` bodies are clamped with a "show more" control.
public struct TextBody: Hashable, Sendable {
  public let segments: [BodySegment]
  public let isLong: Bool

  public init(segments: [BodySegment], isLong: Bool) {
    self.segments = segments
    self.isLong = isLong
  }

  public var hasCustomEmoji: Bool {
    segments.contains {
      if case .customEmoji = $0 { return true }
      return false
    }
  }

  public var mentions: [SyntheticAuthor] {
    segments.compactMap {
      if case .mention(let author) = $0 { return author }
      return nil
    }
  }
}

/// NIP-92 `imeta` dimension in pixels.
public struct MediaDimension: Hashable, Sendable {
  public let width: Int
  public let height: Int

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }
}

public enum MediaKind: Hashable, Sendable {
  case image
  case video
}

/// Media attached to a note.
public enum MediaAttachment: Hashable, Sendable {
  /// One item. Without `dim` the box uses a fixed default aspect (`TimelineLayoutPolicy`).
  case single(kind: MediaKind, dim: MediaDimension?)
  /// Several images in a fixed grid chosen by count (2 to 4).
  case gallery(count: Int)
}

/// Where a quote card comes from.
public enum QuoteSource: Hashable, Sendable {
  /// A `q` tag quote.
  case quote
  /// The first inline `nostr:note`/`nevent`/`naddr` reference in the body.
  case inlineReference
}

/// A quoted or referenced note, shown as a fixed-height card.
public struct QuoteReference: Hashable, Sendable {
  public let source: QuoteSource
  public let author: SyntheticAuthor
  /// The quoted author is muted; once resolved the card shows "muted quote" at the same size.
  public let authorIsMuted: Bool
  public let isLong: Bool

  public init(source: QuoteSource, author: SyntheticAuthor, authorIsMuted: Bool, isLong: Bool) {
    self.source = source
    self.author = author
    self.authorIsMuted = authorIsMuted
    self.isLong = isLong
  }
}

/// Link preview card for the first URL in the body.
public struct LinkPreview: Hashable, Sendable {
  public let url: String
  /// A failed fetch keeps the card with the bare URL.
  public let fetchFails: Bool

  public init(url: String, fetchFails: Bool) {
    self.url = url
    self.fetchFails = fetchFails
  }
}

/// Reply / repost / reaction / zap counts in the action bar.
public struct ActionCounts: Hashable, Sendable {
  public var replies: Int
  public var reposts: Int
  public var reactions: Int
  public var zapSats: Int

  public init(replies: Int = 0, reposts: Int = 0, reactions: Int = 0, zapSats: Int = 0) {
    self.replies = replies
    self.reposts = reposts
    self.reactions = reactions
    self.zapSats = zapSats
  }

  public static let zero = ActionCounts()
}

/// Kind of timeline row.
public enum SyntheticRowKind: Hashable, Sendable {
  /// A note (kind 1), optionally with every part of the 4.5(a) table.
  case note
  /// A repost (kind 6/16) whose target is not stored yet: a fixed-height placeholder card.
  case repost(target: SyntheticAuthor)
  /// A gap between loaded ranges. Loading it inserts events in place.
  case gap
}

/// A synthetic timeline event carrying every part of the plan 4.5(a) table.
public struct SyntheticEvent: Hashable, Sendable, Identifiable {
  public let id: TimelineRowID
  public let kind: SyntheticRowKind
  public let author: SyntheticAuthor
  /// "replying to @name" line; the parent author's short npub until the parent profile resolves.
  public let replyTo: SyntheticAuthor?
  public let body: TextBody
  /// NIP-36 content warning reason. The cover is laid out at once.
  public let contentWarning: String?
  public let media: MediaAttachment?
  public let linkPreview: LinkPreview?
  public let quote: QuoteReference?
  public let finalCounts: ActionCounts

  public init(
    id: TimelineRowID, kind: SyntheticRowKind, author: SyntheticAuthor, replyTo: SyntheticAuthor?,
    body: TextBody, contentWarning: String?, media: MediaAttachment?, linkPreview: LinkPreview?,
    quote: QuoteReference?, finalCounts: ActionCounts
  ) {
    self.id = id
    self.kind = kind
    self.author = author
    self.replyTo = replyTo
    self.body = body
    self.contentWarning = contentWarning
    self.media = media
    self.linkPreview = linkPreview
    self.quote = quote
    self.finalCounts = finalCounts
  }

  /// The row parts this event carries; used for coverage accounting.
  public var parts: Set<RowPart> {
    var parts: Set<RowPart> = []
    if case .gap = kind { return [.gap] }
    parts.insert(.authorLine)
    parts.insert(.actionBar)
    if author.hasNIP05 { parts.insert(.nip05) }
    if case .repost = kind {
      parts.insert(.repostPlaceholder)
      return parts
    }
    if replyTo != nil { parts.insert(.replyContext) }
    parts.insert(body.isLong ? .longText : .shortText)
    if body.hasCustomEmoji { parts.insert(.customEmoji) }
    if !body.mentions.isEmpty { parts.insert(.mention) }
    if contentWarning != nil { parts.insert(.contentWarning) }
    switch media {
    case .single(_, .some): parts.insert(.mediaWithDim)
    case .single(_, .none): parts.insert(.mediaWithoutDim)
    case .gallery: parts.insert(.gallery)
    case nil: break
    }
    if linkPreview != nil { parts.insert(.linkPreview) }
    if let quote {
      parts.insert(quote.source == .quote ? .quoteCard : .inlineNoteReference)
      if quote.authorIsMuted { parts.insert(.mutedQuote) }
    }
    return parts
  }
}

/// The parts of the plan 4.5(a) layout-policy table. Layout-policy tests count coverage by part.
public enum RowPart: String, CaseIterable, Hashable, Sendable {
  case authorLine
  case nip05
  case replyContext
  case repostPlaceholder
  case shortText
  case longText
  case customEmoji
  case mention
  case inlineNoteReference
  case contentWarning
  case mediaWithDim
  case mediaWithoutDim
  case gallery
  case linkPreview
  case quoteCard
  case mutedQuote
  case actionBar
  case gap
}
