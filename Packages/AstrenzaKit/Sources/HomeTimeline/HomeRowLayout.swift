import NostrKit
import ResolverCore

/// What a home row's height depends on beyond what the row is first shown with (decision 0002, "Content-sized rows"):
/// rows size to their content, so a resolve that changes this value changes the row's height, and the timeline declares
/// that change in the batch that applies it (measured and compensated there, held during a momentum). A resolve that
/// leaves it equal draws inside the sizes the row already has. The link card and a single picture without `imeta dim`
/// size to what resolves, a repost to its stored target and a quote card to its stored note; the other media boxes are
/// known from the event.
public struct HomeRowLayout: Hashable, Sendable {
  /// The link card, when the row draws one.
  public var link: HomeLinkCardLayout?
  /// The media boxes, when the row draws them.
  public var media: HomeMediaLayout?
  /// What a repost draws under its strip, when the row is a repost.
  public var repost: HomeRepostLayout?
  /// The quote card, when the row draws one.
  public var quote: HomeQuoteLayout?
  /// The names the row's text and its quote card's draw for the people they mention: one that arrives, or changes, can
  /// break the lines elsewhere. Text rather than a picture of a fixed width, which could not be a link.
  public var mentions: [PublicKey: String]
  /// The version of the article the row, or its quote card, draws: a newer one has other words.
  public var article: EventID?
  /// The post's content warning covers its text, media and cards: a tap reveals them.
  public var isCovered: Bool
  /// A muted post's one line of a fixed height stands for all of it: a tap shows the post.
  public var isCollapsed: Bool
  /// What the row of a profile's pinned post draws beside it.
  public var pin: HomePinLayout?
  /// A row of Mentions with several people has their pictures on a line and what they did on the next; with one person
  /// it is one line. It gets the other form as a late change, not as a resolve (`HomeLateChange.reshape`).
  public var isSeveral: Bool

  public init(
    link: HomeLinkCardLayout? = nil, media: HomeMediaLayout? = nil, repost: HomeRepostLayout? = nil,
    quote: HomeQuoteLayout? = nil, mentions: [PublicKey: String] = [:], article: EventID? = nil,
    isCovered: Bool = false, isCollapsed: Bool = false, pin: HomePinLayout? = nil, isSeveral: Bool = false
  ) {
    self.link = link
    self.media = media
    self.repost = repost
    self.quote = quote
    self.mentions = mentions
    self.article = article
    self.isCovered = isCovered
    self.isCollapsed = isCollapsed
    self.pin = pin
    self.isSeveral = isSeveral
  }
}

/// What a quote card draws (decision 0002, "Quote cards"). The quoted note's text, its author line and the line of its
/// own quote are fixed for its id, so only these forms and its media's layout can change once it shows. An article's
/// change with its version (`HomeRowLayout.article`).
public enum HomeQuoteLayout: Hashable, Sendable {
  /// One line of a fixed height: the note is not stored (loading, not found, failed), was deleted by its author, is a
  /// kind the card does not draw, or is muted.
  case small
  /// The note's author line and its content warning's line with the reveal button.
  case covered
  /// The note: its author line, its text, its media at `media` (`nil`: none) and the line of its own quote.
  case note(media: HomeMediaLayout?)
}

/// What a repost row draws under its strip (decision 0002, "Reposts"). The target's text and content warning are fixed
/// for its id, so only its own layout (its link card, media and quote card) can change once it shows.
public indirect enum HomeRepostLayout: Hashable, Sendable {
  /// One placeholder of a fixed height: the target is not stored (loading, not found, failed), was deleted by its
  /// author, is a kind the row does not draw, or is muted.
  case placeholder
  /// The stored target as a full post, at its own layout.
  case post(HomeRowLayout)
}

/// The form of a link card, and what in it sizes the card.
public enum HomeLinkCardLayout: Hashable, Sendable {
  /// The host and the URL, one line each: before the page is read, when it cannot be read or names nothing (or only a
  /// picture the loader refuses), and in mobile data mode before a tap. One height for a given Dynamic Type size and
  /// width.
  case plain
  /// The host, the title (two lines at most) and the description (two lines at most), without a picture.
  case compact(title: String?, description: String?)
  /// The picture on top at `aspect` (hundredths of width / height), then the host, title and description.
  case large(aspect: Int, title: String?, description: String?)

  /// The aspect of a picture whose size is not known yet (hundredths): the shape most pages give their picture.
  public static let defaultAspect = 191
  /// The aspects a large card's picture takes (hundredths): a wider picture is cropped to the widest, a taller one to
  /// the tallest, whose height at the text column's width is near 0.7 of the screen's width (the column is about 0.8
  /// of it), the single media picture's cap (`HomeMediaLayout.capAspect`).
  public static let aspects = HomeMediaLayout.capAspect...HomeMediaLayout.imageAspects.upperBound

  /// `size`'s aspect in hundredths, within `aspects`: rounded, so the same picture always gives the same card.
  public static func aspect(of size: PictureSize) -> Int {
    let hundredths = (Double(size.width) * 100 / Double(size.height)).rounded()
    return Int(min(max(hundredths, Double(aspects.lowerBound)), Double(aspects.upperBound)))
  }
}

extension HomePost {
  /// The row's layout (`HomeRowLayout`). `loadable` says whether a picture URL may be asked for at all: a picture
  /// that may not gives the card no picture.
  public func rowLayout(loadable: (String) -> Bool) -> HomeRowLayout {
    guard !mute.isOneLine else { return HomeRowLayout(isCollapsed: true) }
    return HomeRowLayout(
      link: linkCardLayout(loadable: loadable), media: mediaLayout, repost: repostLayout(loadable: loadable),
      quote: quoteLayout, mentions: drawnMentionNames, article: drawnArticle, isCovered: isCovered, pin: pinLayout,
      isSeveral: crowd?.isSeveral ?? false)
  }

  /// The names drawn in the text, unless a content warning covers it, and in the text of the quote card's note.
  private var drawnMentionNames: [PublicKey: String] {
    let own = isCovered ? [:] : mentionNames
    guard case .note = quoteLayout, let quoted = card?.post else { return own }
    return own.merging(quoted.mentionNames) { first, _ in first }
  }

  /// The version of the article drawn, here or in the quote card.
  private var drawnArticle: EventID? {
    if article != nil { return id }
    guard case .note = quoteLayout, let quoted = card?.post, quoted.article != nil else { return nil }
    return quoted.id
  }

  /// A quote card's: none without a quote, under a content warning's cover (it draws only the cover) or in a repost (the
  /// post it draws has its own). The post an activity is about stands in the same card.
  var quoteLayout: HomeQuoteLayout? {
    guard !isCovered, let card else { return nil }
    if case .repost = body { return nil }
    guard let quoted = card.post else { return .small }
    if quoted.isCovered(revealed: card.revealed) { return .covered }
    return .note(media: quoted.drawnMediaLayout)
  }

  /// Whether the post's own row, or the repost that draws it, shows its content warning instead of its content.
  public var isCovered: Bool { isCovered(revealed: isRevealed) }

  /// Whether a card draws this post's content warning instead of its content.
  public func isCovered(revealed: Bool) -> Bool { contentWarning != nil && !revealed }

  /// A repost's: its stored target's layout, else the placeholder; `nil` for a note.
  func repostLayout(loadable: (String) -> Bool) -> HomeRepostLayout? {
    guard case .repost(_, _, let post) = body else { return nil }
    return post.map { .post($0.rowLayout(loadable: loadable)) } ?? .placeholder
  }

  /// The link card's form: none under a content warning's cover or in a repost (neither draws the card).
  func linkCardLayout(loadable: (String) -> Bool) -> HomeLinkCardLayout? {
    guard link != nil, !isCovered else { return nil }
    if case .repost = body { return nil }
    guard resolved.linkRead, let preview = resolved.linkPreview else { return .plain }
    guard let image = preview.image, loadable(image) else {
      // A page that names only a picture the loader refuses has nothing for the card to show but its URL.
      guard preview.title != nil || preview.description != nil else { return .plain }
      return .compact(title: preview.title, description: preview.description)
    }
    let size = preview.imageSize ?? resolved.linkPictureSize
    let aspect = size.map(HomeLinkCardLayout.aspect) ?? HomeLinkCardLayout.defaultAspect
    return .large(aspect: aspect, title: preview.title, description: preview.description)
  }
}
