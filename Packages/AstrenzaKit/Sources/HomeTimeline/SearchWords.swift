import Foundation

/// The words of a search, looked for as muted words are: without case and width (`MuteText`). Each may be part of a
/// longer word: many scripts write none apart.
public struct SearchWords: Hashable, Sendable {
  /// As typed, its white space made single spaces: what a relay is asked for.
  public let text: String
  private let words: [[Unicode.Scalar]]

  /// Of a longer text only the start counts.
  static let maximumLength = 256

  /// `nil` when nothing but white space is left.
  public init?(_ text: String) {
    let parts = text.prefix(Self.maximumLength).split(whereSeparator: \.isWhitespace)
    self.text = parts.joined(separator: " ")
    words = parts.map { MuteText(String($0)).scalars }.filter { !$0.isEmpty }
    if words.isEmpty { return nil }
  }

  /// The words as a name is looked for: "@alice" is written for "alice".
  public var asName: SearchWords { text.hasPrefix("@") ? SearchWords(String(text.dropFirst())) ?? self : self }

  /// Every word is in one of the texts.
  public func areIn(_ texts: [FoldedText]) -> Bool {
    words.allSatisfy { word in texts.contains { $0.holds(word) } }
  }

  /// One of the words is in one of the texts.
  public func isAnyIn(_ texts: [FoldedText]) -> Bool {
    words.contains { word in texts.contains { $0.holds(word) } }
  }

  /// A text begins with the first word.
  public func begin(_ texts: [FoldedText]) -> Bool {
    texts.contains { text in words.first.map { text.text.has($0, at: 0) } ?? false }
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
