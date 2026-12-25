/// Where a word goes on, in any script.
extension Unicode.Scalar {
  /// A letter, a digit, an underscore, or a mark, which belongs to the letter before it.
  public var isWordPart: Bool {
    switch properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
      .letterNumber, .otherNumber, .nonspacingMark, .spacingMark:
      true
    default: self == "_"
    }
  }

  /// The same of a script that puts spaces between its words: next to one, a word is not over.
  public var isSpacedWordPart: Bool { isWordPart && !isWrittenWithoutSpaces }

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

extension Hashtag {
  /// A character of a hashtag's name.
  public static func isPart(_ character: Character) -> Bool { ContentScanner.isHashtagCharacter(character) }

  /// A `#` after this character may begin a hashtag; `nil`: it is the first of the text.
  public static func mayBegin(after previous: Character?) -> Bool {
    guard let previous else { return true }
    return !isPart(previous) && !"&/#＃".contains(previous)
  }
}
