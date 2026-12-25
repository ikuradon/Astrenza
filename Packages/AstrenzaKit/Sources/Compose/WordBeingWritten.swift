import ContentParser
import NostrKit

/// The name, the hashtag or the emoji that is being written: what stands between its sign and the cursor (docs/spec.md,
/// "The composer"). The signs of a Japanese keyboard count as the others.
public struct WordBeingWritten: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case person
    case hashtag
    /// `:shortcode`, once it has a letter: a colon alone is just that.
    case emoji
  }

  public let kind: Kind
  /// Without the sign; empty right after that of a name or a hashtag.
  public let typed: String
  /// The sign and what was typed, in the text.
  public let range: Range<String.Index>

  /// A longer one is no name.
  private static let limit = 64

  /// `nil`: the cursor is in no such word.
  public init?(in text: String, at cursor: String.Index) {
    let line =
      text[..<cursor].suffix(Self.limit).split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace)
      .last ?? ""
    for index in line.indices.reversed() {
      let typed = line[line.index(after: index)...]
      let previous = text[..<index].last
      if "@＠".contains(line[index]), Self.nameMayBegin(after: previous) {
        kind = .person
      } else if "#＃".contains(line[index]), Hashtag.mayBegin(after: previous), typed.allSatisfy(Hashtag.isPart) {
        kind = .hashtag
      } else if ":：".contains(line[index]), Self.nameMayBegin(after: previous),
        CustomEmoji.isValidShortcode(String(typed))
      {
        kind = .emoji
      } else {
        continue
      }
      self.typed = String(typed)
      range = index..<cursor
      return
    }
    return nil
  }

  /// What to look for. The letter a syllable begins with waits for the rest of it (「はn」 on the way to 「はな」).
  public var query: String {
    let scalars = typed.unicodeScalars
    guard let last = scalars.lastIndex(where: { !$0.isSpacedWordPart }), scalars[last].isWordPart else { return typed }
    return String(typed[...last])
  }

  /// An "@" after this character may begin a name: not one in an address or a link. Many scripts write no space before it.
  static func nameMayBegin(after previous: Character?) -> Bool {
    guard let previous, let scalar = previous.unicodeScalars.last else { return true }
    return !scalar.isSpacedWordPart && !"@＠/=&%+-~".contains(previous)
  }

  /// A sign put in after this character needs a space before it to begin a word.
  public static func needsSpace(for kind: Kind, after previous: Character?) -> Bool {
    switch kind {
    case .person, .emoji: !nameMayBegin(after: previous)
    case .hashtag: !Hashtag.mayBegin(after: previous)
    }
  }
}
