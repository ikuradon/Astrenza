import ContentParser
import NostrKit
import ResolverCore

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
