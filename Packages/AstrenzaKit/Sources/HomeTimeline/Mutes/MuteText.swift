import Foundation

/// A text as muted words and hashtags are looked for in it: compatibility forms and case folded (NFKC, then lowercase),
/// so that a half-width, a full-width and a capital letter are one.
struct MuteText {
  let scalars: [Unicode.Scalar]

  init(_ text: String) {
    scalars = Array(text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars)
  }

  /// The hashtag is in the text: `#` and its name, not as the start of a longer one.
  func has(hashtag name: [Unicode.Scalar]) -> Bool {
    for start in scalars.indices where scalars[start] == "#" {
      let end = start + 1 + name.count
      if has(name, at: start + 1), end == scalars.count || !scalars[end].isWordPart { return true }
    }
    return false
  }

  func has(_ part: [Unicode.Scalar], at start: Int) -> Bool {
    start + part.count <= scalars.count && scalars[start..<start + part.count].elementsEqual(part)
  }
}

/// A muted word: any text without its case and width. Where it starts or ends with a letter of a script written with
/// spaces, the letters of such a script may not go on there: "art" is not in "start", but "AI" is in "生成AIは".
struct MutedWord: Sendable {
  private let scalars: [Unicode.Scalar]
  private let startsWord: Bool
  private let endsWord: Bool

  /// Nil when nothing but white space is left of it.
  init?(_ word: String) {
    scalars = MuteText(word.trimmingCharacters(in: .whitespacesAndNewlines)).scalars
    guard let first = scalars.first, let last = scalars.last else { return nil }
    startsWord = first.isSpacedWordPart
    endsWord = last.isSpacedWordPart
  }

  func isIn(_ text: MuteText) -> Bool {
    guard text.scalars.count >= scalars.count else { return false }
    for start in 0...text.scalars.count - scalars.count where text.has(scalars, at: start) {
      let end = start + scalars.count
      let goesOnBefore = startsWord && start > 0 && text.scalars[start - 1].isSpacedWordPart
      let goesOnAfter = endsWord && end < text.scalars.count && text.scalars[end].isSpacedWordPart
      if !goesOnBefore, !goesOnAfter { return true }
    }
    return false
  }
}

extension Unicode.Scalar {
  /// A letter, a digit, an underscore, or a mark, which belongs to the letter before it.
  var isWordPart: Bool {
    switch properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
      .letterNumber, .otherNumber, .nonspacingMark, .spacingMark:
      true
    default: self == "_"
    }
  }

  fileprivate var isSpacedWordPart: Bool { isWordPart && !isWrittenWithoutSpaces }

  /// Of a script that puts no space between words (Thai, Lao, Burmese, Khmer, Chinese, Japanese), or, as Korean does,
  /// writes particles right after them.
  private var isWrittenWithoutSpaces: Bool {
    switch value {
    case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1100...0x11FF, 0x1780...0x17FF, 0x2E80...0x9FFF, 0xA960...0xA97F,
      0xAC00...0xD7FF, 0xF900...0xFAFF, 0x1AFF0...0x1B16F, 0x20000...0x3FFFF:
      true
    default: false
    }
  }
}
