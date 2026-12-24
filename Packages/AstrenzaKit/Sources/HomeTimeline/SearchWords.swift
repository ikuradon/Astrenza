import Foundation

/// The words of a search or of a timeline's condition, looked for as muted words are: without case and width
/// (`MuteText`).
public struct SearchWords: Hashable, Sendable {
  /// As typed, its white space made single spaces: what a relay is asked for.
  public let text: String
  private let words: [MutedWord]

  /// Of a longer text only the start counts.
  public static let maximumLength = 256

  /// `nil` when nothing but white space is left.
  public init?(_ text: String) {
    let start = text.prefix(Self.maximumLength)
    var parts = start.split(whereSeparator: \.isWhitespace)
    // The piece left of a word the end cuts through is another word, and a short one is in nearly every text. A search
    // for nothing but one long word goes by its start.
    if parts.count > 1, start.last?.isWhitespace == false, text[start.endIndex...].first?.isWhitespace == false {
      parts.removeLast()
    }
    self.text = parts.joined(separator: " ")
    words = parts.compactMap { MutedWord(String($0)) }
    if words.isEmpty { return nil }
  }

  /// Not all of `text` would count.
  public static func isTooLong(_ text: String) -> Bool {
    text.dropFirst(maximumLength).contains { !$0.isWhitespace }
  }

  /// The words as a name is looked for: "@alice" is written for "alice".
  public var asName: SearchWords { text.hasPrefix("@") ? SearchWords(String(text.dropFirst())) ?? self : self }

  /// Every word is in one of the texts. It may be part of a longer one there: many scripts write none apart.
  public func areIn(_ texts: [FoldedText]) -> Bool {
    words.allSatisfy { word in texts.contains { $0.holds(word.scalars) } }
  }

  /// One of the words is in the text as a muted word would be: "art" is not in "start".
  public func isAnyIn(_ text: FoldedText) -> Bool {
    words.contains { $0.isIn(text.text) }
  }

  /// A text begins with the first word.
  public func begin(_ texts: [FoldedText]) -> Bool {
    texts.contains { text in words.first.map { text.text.has($0.scalars, at: 0) } ?? false }
  }
}

/// A text without its case and width, to look for many searches in.
public struct FoldedText: Sendable {
  let text: MuteText

  public init(_ text: String) { self.text = MuteText(text) }

  func holds(_ word: [Unicode.Scalar]) -> Bool {
    guard let first = word.first, text.scalars.count >= word.count else { return false }
    return text.scalars.indices.dropLast(word.count - 1).contains {
      text.scalars[$0] == first && text.has(word, at: $0)
    }
  }
}
