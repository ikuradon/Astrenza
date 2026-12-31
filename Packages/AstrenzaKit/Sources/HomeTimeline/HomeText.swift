import ContentParser
import NostrKit
import ResolverCore

/// The parts of a note's content the row lays out, from the shared parse (`NoteContent`): the text and its runs, the
/// media boxes, the link cards' URLs and the quoted notes. A row has one card of each; an opened post more
/// (`ContentLimits.cards`).
struct HomeText {
  let text: String
  let runs: [HomeTextRun]
  let blocks: [HomeTextBlock]
  let media: [HomeMedia]
  let links: [String]
  /// The quoted notes, each with where it may be found: the quote card's reference's relays (its own, then the `q` tags'
  /// for it) and author, then the `q` tags' for the quoted post; the note itself references it.
  let quotes: [HomeCardNote]
  /// See `NoteContent.hasMoreCards`.
  let hasMoreCards: Bool

  init(event: Event, limits: ContentLimits = .standard) {
    if let article = ArticleFacts(event: event) {
      // Only what describes an article is shown of it: its summary as the text and its picture. Nothing in its Markdown
      // is a link, a picture or a quote of the row's.
      text = article.summary ?? ""
      runs = article.summary.map { [.text($0)] } ?? []
      blocks = [.text(runs)]
      media =
        article.picture.flatMap(LinkPreview.pictureURL).map { url in
          [HomeMedia(url: url, attachment: event.mediaAttachment(for: url), isVideo: false)]
        } ?? []
      (links, quotes, hasMoreCards) = ([], [], false)
      return
    }
    let content = NoteContent(event: event, limits: limits)
    text = content.displayText
    runs = HomeTextRun.runs(of: content)
    blocks = HomeTextBlock.blocks(of: content)
    media = content.media.map(HomeMedia.init)
    links = content.links
    quotes = content.quotes.map { quote in
      var hints = NoteHints(referencing: [event.id])
      for case .reference(let reference) in content.parts.lazy.map(\.kind)
      where reference.isQuoteCard && reference.entity.post == quote {
        hints.add(explicit: reference.relays)
        hints.author = reference.entity.postHints.author
      }
      for tag in event.quotes where tag.post == quote { hints = hints.merged(with: tag.hints) }
      return HomeCardNote(name: quote, hints: hints)
    }
    hasMoreCards = content.hasMoreCards
  }
}

extension HomeMedia {
  /// An item with the `imeta dim`, `alt` and `blurhash` of its URL.
  init(_ link: WebLink) { self.init(url: link.url, attachment: link.attachment, isVideo: link.kind == .video) }

  init(url: String, attachment: MediaAttachment?, isVideo: Bool) {
    self.init(
      url: url, isVideo: isVideo, width: attachment?.dimensions?.width, height: attachment?.dimensions?.height,
      alt: attachment?.alt, blurhash: attachment?.blurhash.flatMap(Blurhash.init))
  }
}
