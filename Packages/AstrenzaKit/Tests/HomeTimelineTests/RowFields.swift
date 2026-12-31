import NostrKit

@testable import HomeTimeline

/// What a home row shows of a note's content: every field the row lays out or draws from it.
struct RowFields: Equatable {
  var text: String
  var media: [HomeMedia]
  var link: String?
  var quote: PostName?
  var emoji: [String: String]
  var runs: [HomeTextRun]
  /// The content names a note or a person.
  let hasReference: Bool

  init(reference event: Event) {
    let parsed = WordSplitHomeText(event: event)
    let emoji = event.customEmojiByShortcode.mapValues(\.imageURL)
    hasReference = !WordSplitReferences.find(in: event.content).isEmpty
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
    hasReference = !WordSplitReferences.find(in: event.content).isEmpty
    text = post?.text ?? ""
    if case .media(let boxes)? = post?.body { media = boxes } else { media = [] }
    link = post?.link
    quote = post?.quote
    emoji = post?.emoji ?? [:]
    runs = HomeEmojiText.runs(text, emoji: event.customEmojiByShortcode.mapValues(\.imageURL))
  }

  /// The text to compare. The reference that became the quote card leaves the row's text, which the reference
  /// implementation keeps as it is: with a reference in the content, both are compared without any, word by word.
  private var words: String {
    hasReference ? Self.words(of: text) : text
  }

  /// The runs to compare: a text of nothing but references is none.
  private var drawnRuns: [HomeTextRun] {
    runs.filter { run in
      guard case .text(let text) = run, hasReference else { return true }
      return !Self.words(of: text).isEmpty
    }
  }

  private static func words(of text: String) -> String {
    var rest = text
    for reference in WordSplitReferences.find(in: text).reversed() {
      // With every scheme before it: the parser's reference takes a doubled one too.
      var range = reference.range
      while rest[..<range.lowerBound].lowercased().hasSuffix(NostrURI.scheme) {
        range = rest.index(range.lowerBound, offsetBy: -NostrURI.scheme.count)..<range.upperBound
      }
      rest.removeSubrange(range)
    }
    return rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// One line per field that differs, `field: before -> after`.
  static func changes(_ before: RowFields, _ after: RowFields) -> [String] {
    var lines: [String] = []
    func note(_ field: String, _ lhs: String, _ rhs: String) {
      if lhs != rhs { lines.append("\(field): \(lhs) -> \(rhs)") }
    }
    note("text", before.words.debugDescription, after.words.debugDescription)
    note("media", before.media.map(\.url).description, after.media.map(\.url).description)
    note("video", before.media.map(\.isVideo).description, after.media.map(\.isVideo).description)
    note("link", before.link.debugDescription, after.link.debugDescription)
    note("quote", before.quote?.tagValue ?? "nil", after.quote?.tagValue ?? "nil")
    note("emoji", before.emoji.keys.sorted().description, after.emoji.keys.sorted().description)
    note("runs", "\(before.drawnRuns.count)", "\(after.drawnRuns.count)")
    return lines
  }
}
