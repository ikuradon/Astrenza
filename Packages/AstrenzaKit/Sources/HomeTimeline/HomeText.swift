import ContentParser
import NostrKit
import ResolverCore

/// The parts of a note's content the row lays out, from the shared parse (`NoteContent`): the text and its runs, the
/// media boxes, the link card's URL and the quoted note.
struct HomeText {
  let text: String
  let runs: [HomeTextRun]
  let blocks: [HomeTextBlock]
  let media: [HomeMedia]
  let link: String?
  let quote: PostName?
  /// Where the quoted note may be found: the quote card's reference's relays (its own, then the `q` tags' for it) and
  /// author, then the `q` tags' for the quoted post; the note itself references it.
  let quoteHints: NoteHints

  init(event: Event) {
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
      (link, quote, quoteHints) = (nil, nil, NoteHints())
      return
    }
    let content = NoteContent(event: event)
    text = content.displayText
    runs = HomeTextRun.runs(of: content)
    blocks = HomeTextBlock.blocks(of: content)
    media = content.media.map(HomeMedia.init)
    link = content.link
    quote = content.quote
    var hints = NoteHints(referencing: [event.id])
    if let quote = content.quote {
      for part in content.parts {
        guard case .reference(let reference) = part.kind, reference.isQuoteCard else { continue }
        hints.add(explicit: reference.relays)
        hints.author = reference.entity.postHints.author
        break
      }
      for tag in event.quotes where tag.post == quote { hints = hints.merged(with: tag.hints) }
    }
    quoteHints = hints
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
