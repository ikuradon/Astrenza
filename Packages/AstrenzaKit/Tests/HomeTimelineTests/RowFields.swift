import NostrKit

@testable import HomeTimeline

/// What a home row shows of a note's content: every field the row lays out or draws from it.
struct RowFields: Equatable {
  var text: String
  var media: [HomeMedia]
  var link: String?
  var quote: EventID?
  var emoji: [String: String]
  var runs: [HomeTextRun]

  init(reference event: Event) {
    let parsed = WordSplitHomeText(event: event)
    let emoji = event.customEmojiByShortcode.mapValues(\.imageURL)
    text = parsed.text
    media = parsed.media
    link = parsed.link
    quote = parsed.quote
    runs = WordSplitEmojiText.runs(parsed.text, emoji: emoji)
    self.emoji = runs.reduce(into: [:]) { drawn, run in
      if case .emoji(let shortcode, let url) = run { drawn[shortcode] = url }
    }
  }

  init(parsed event: Event) {
    let post = HomePost(event: event)
    text = post?.text ?? ""
    if case .media(let boxes)? = post?.body { media = boxes } else { media = [] }
    link = post?.link
    quote = post?.quote
    emoji = post?.emoji ?? [:]
    runs = HomeEmojiText.runs(text, emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
  }

  /// One line per field that differs, `field: before -> after`.
  static func changes(_ before: RowFields, _ after: RowFields) -> [String] {
    var lines: [String] = []
    func note(_ field: String, _ lhs: String, _ rhs: String) {
      if lhs != rhs { lines.append("\(field): \(lhs) -> \(rhs)") }
    }
    note("text", before.text.debugDescription, after.text.debugDescription)
    note("media", before.media.map(\.url).description, after.media.map(\.url).description)
    note("video", before.media.map(\.isVideo).description, after.media.map(\.isVideo).description)
    note("link", before.link.debugDescription, after.link.debugDescription)
    note("quote", before.quote.debugDescription, after.quote.debugDescription)
    note("emoji", before.emoji.keys.sorted().description, after.emoji.keys.sorted().description)
    note("runs", "\(before.runs.count)", "\(after.runs.count)")
    return lines
  }
}
