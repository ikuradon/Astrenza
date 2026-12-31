/// What a card and a page show of an article (NIP-23): the tags that describe it. The text itself is Markdown, which
/// the app does not draw. All of it is untrusted: on one line, and cut.
public struct ArticleFacts: Hashable, Sendable {
  public static let titleLength = 200
  public static let summaryLength = 1_000

  /// Nil when the author gave none.
  public let title: String?
  public let summary: String?
  /// The URL of its picture as written.
  public let picture: String?

  /// Nil for an event that is no article.
  public init?(event: Event) {
    guard event.kind == PostKinds.article else { return nil }
    func value(_ name: String) -> String? { event.tags.first { $0.name == name && $0.value != nil }?.value }
    title = value("title").flatMap { Self.line($0, limit: Self.titleLength) }
    summary = value("summary").flatMap { Self.line($0, limit: Self.summaryLength) }
    picture = value("image")
  }

  /// `text` on one line, its end cut with an ellipsis; nil when nothing is left. By scalars first, eight to a character:
  /// one letter holds any number of marks.
  private static func line(_ text: String, limit: Int) -> String? {
    let start = String(text.unicodeScalars.prefix(limit * 8))
    let words = start.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !words.isEmpty else { return nil }
    let isCut = words.count > limit || start.unicodeScalars.count < text.unicodeScalars.count
    return isCut ? "\(words.prefix(limit - 1))…" : words
  }
}
