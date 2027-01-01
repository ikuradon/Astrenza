import ContentParser
import NostrKit

/// One row of an opened post (docs/spec.md, "Post detail"), in the order they stand. A post with cards is several, so
/// that a card which grows moves the others as any row of the list does, and only the cards near the screen are asked for.
public enum HomePostPart: Hashable, Sendable {
  /// All of it: a post without cards, or one that its content warning covers.
  case whole
  /// The author, and the words up to the first card.
  case head([HomeTextRun])
  /// The words between two cards, or after one.
  case text([HomeTextRun])
  case media
  /// One quote or one link, which the post with this id has (`HomePost.opened(_:)`).
  case card(EventID)
  /// There are more quotes or links than cards.
  case more
  /// The date and the buttons.
  case foot
}

extension HomePost {
  /// Quotes an opened post has a card for, at most, and links: an event can name thousands.
  static let maximumOpenedCards = 10

  /// `event` as its own page shows it: the post, which has no card of its own but names them all in its `parts`, then a
  /// post for each card, with nothing but that. Each of these has an id of its own, so its card is asked for, filled,
  /// muted, measured and shown by a tap like that of any post, by itself.
  public static func opened(_ event: Event) -> [HomePost] {
    // An article's text is its author's description, which has no cards.
    guard event.isDrawnAsPost, event.articleAddress == nil else {
      guard var post = HomePost(event: event) else { return [] }
      post.client = client(of: event)
      return [post]
    }
    let parsed = HomeText(event: event, limits: ContentLimits(cards: maximumOpenedCards))
    var post = HomePost(event, saying: parsed, hasCards: false)
    let rows = OpenedRows(event, saying: parsed)
    if !rows.cards.isEmpty { post.parts = rows.parts }
    post.client = client(of: event)
    return [post] + rows.cards
  }

  /// The name in the `client` tag (NIP-89), on one line. Anybody can write anything there: it is cut, and what would turn
  /// the words around it or is not to be seen is left out.
  static func client(of event: Event) -> String? {
    guard let name = event.tags(named: "client").first?.value else { return nil }
    let shown = name.unicodeScalars.prefix(maximumClientName * 8).filter {
      ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        || $0.properties.isWhitespace
    }
    let words = String(String.UnicodeScalarView(shown)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.isEmpty ? nil : String(words.prefix(maximumClientName))
  }

  static let maximumClientName = 40

  /// The rows it is now.
  public var shownParts: [HomePostPart] { parts.isEmpty || isCovered ? [.whole] : parts }
}

/// The rows of an opened post, and the posts that have its cards.
private struct OpenedRows {
  private let event: Event
  private(set) var parts: [HomePostPart] = []
  private(set) var cards: [HomePost] = []
  /// Those that have no place yet.
  private var quotes: [HomeCardNote]

  init(_ event: Event, saying parsed: HomeText) {
    (self.event, quotes) = (event, parsed.quotes)
    for block in parsed.blocks { add(block) }
    if parts.isEmpty { parts.append(.head([])) }
    if !parsed.media.isEmpty { parts.append(.media) }
    for link in parsed.links { addCard(link: link) }
    // As in a list, a quote that no words follow stands last.
    for quote in quotes { addCard(quote: quote) }
    if parsed.hasMoreCards { parts.append(.more) }
    parts.append(.foot)
  }

  private mutating func add(_ block: HomeTextBlock) {
    switch block {
    case .text(let runs): parts.append(parts.isEmpty ? .head(runs) : .text(runs))
    case .quote(let name):
      guard let index = quotes.firstIndex(where: { $0.name == name }) else { return }
      if parts.isEmpty { parts.append(.head([])) }
      addCard(quote: quotes.remove(at: index))
    }
  }

  private mutating func addCard(link: String? = nil, quote: HomeCardNote? = nil) {
    let card = HomePost(
      id: nextID, author: event.pubkey, createdAt: event.createdAt, text: "", link: link, quote: quote?.name,
      card: quote)
    cards.append(card)
    parts.append(.card(card.id))
  }

  /// An id that no event has: they are hashes, and nobody finds two that differ in their last byte alone.
  private var nextID: EventID {
    var bytes = event.id.bytes
    bytes[bytes.count - 1] ^= UInt8(cards.count + 1)
    guard let id = EventID(bytes: bytes) else { preconditionFailure("an id has \(bytes.count) bytes") }
    return id
  }
}

// MARK: In a conversation

extension HomeMaterializer {
  /// The post a detail was opened for, as its page shows it. Its cards' posts are none of the list's: `order` does not
  /// have them, and their ids stand in `openedCards`.
  mutating func withOpenedCards(_ post: HomePost, batch: [EventID: Event]) -> HomePost {
    guard post.id == alwaysShown, let event = batch[post.id] else { return post }
    let shown = HomePost.opened(event)
    openedCards = shown.dropFirst().map(\.id)
    for card in shown.dropFirst() {
      posts[card.id] = withCard(withKnownResults(withKnownProfiles(card)), row: card.id, batch: batch)
    }
    var opened = shown.first ?? post
    opened.mute = post.mute
    return opened
  }
}
