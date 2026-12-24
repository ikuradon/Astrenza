import Foundation

/// A text as muted words and hashtags are looked for in it: compatibility forms and case folded (NFKC, then lowercase),
/// so that a half-width, a full-width and a capital letter are one. A run of white space is one space, a curly
/// apostrophe a straight one, and whether a sign is drawn as an emoji does not matter.
struct MuteText {
  /// Of a longer text only the start is searched: others choose the texts, and a read waits for every one.
  static let maximumLength = 16 * 1024
  /// Marks on one letter. Putting them in order takes time that grows with the square of their number; Unicode's own
  /// limit for text streams is 30.
  private static let maximumMarks = 30

  let scalars: [Unicode.Scalar]

  init(_ text: String) {
    if let ascii = Self.ascii(text) {
      scalars = ascii
      return
    }
    var kept = String.UnicodeScalarView()
    var marks = 0
    for scalar in text.unicodeScalars.prefix(Self.maximumLength) where !scalar.isVariationSelector {
      marks = scalar.isMark ? marks + 1 : 0
      if marks <= Self.maximumMarks { kept.append(scalar) }
    }
    // Composed again at the end: NFKC leaves a half-width voiced sound mark beside its letter ("ｶﾞ").
    let folded = String(kept).precomposedStringWithCompatibilityMapping.lowercased()
      .precomposedStringWithCanonicalMapping
    var scalars: [Unicode.Scalar] = []
    scalars.reserveCapacity(folded.unicodeScalars.count)
    for scalar in folded.unicodeScalars {
      if scalar.properties.isWhitespace {
        if scalars.last != " " { scalars.append(" ") }
      } else {
        scalars.append(scalar == "\u{2019}" ? "'" : scalar)
      }
    }
    self.scalars = scalars
  }

  /// A text of ASCII characters alone, for which the steps above come down to this: a search reads every stored post.
  private static func ascii(_ text: String) -> [Unicode.Scalar]? {
    var scalars: [Unicode.Scalar] = []
    scalars.reserveCapacity(min(text.utf8.count, maximumLength))
    for byte in text.utf8.prefix(maximumLength) {
      switch byte {
      case 0x80...: return nil
      case 0x09...0x0D, 0x20: if scalars.last != " " { scalars.append(" ") }
      case 0x41...0x5A: scalars.append(Unicode.Scalar(byte + 0x20))
      default: scalars.append(Unicode.Scalar(byte))
      }
    }
    return scalars
  }

  /// The hashtag is in the text, where the app shows one: `#` and its name, not inside a word or a link and not as the
  /// start of a longer one.
  func has(hashtag name: [Unicode.Scalar]) -> Bool {
    for start in scalars.indices where scalars[start] == "#" && has(name, at: start + 1) {
      if start > 0, scalars[start - 1].isWordPart || "&/#".unicodeScalars.contains(scalars[start - 1]) { continue }
      if endsHashtag(at: start + 1 + name.count) { return true }
    }
    return false
  }

  /// No letter goes on at `end`, or a link begins there ("#写真https://…").
  private func endsHashtag(at end: Int) -> Bool {
    if end == scalars.count || !scalars[end].isWordPart || has(Self.reference, at: end) { return true }
    return !scalars[end - 1].isASCII && Self.schemes.contains { has($0, at: end) }
  }

  private static let reference = Array("nostr:".unicodeScalars)
  private static let schemes = ["https://", "http://"].map { Array($0.unicodeScalars) }

  func has(_ part: [Unicode.Scalar], at start: Int) -> Bool {
    start + part.count <= scalars.count && scalars[start..<start + part.count].elementsEqual(part)
  }
}

/// A muted word: any text without its case and width. Where it starts or ends with a letter of a script written with
/// spaces, the letters of such a script may not go on there: "art" is not in "start", but "AI" is in "生成AIは".
struct MutedWord: Hashable, Sendable {
  let scalars: [Unicode.Scalar]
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
  /// Says whether the sign before it is drawn as text or as an emoji.
  fileprivate var isVariationSelector: Bool { value == 0xFE0E || value == 0xFE0F }

  /// Belongs to the letter before it, or does once compatibility forms are folded (the half-width voiced sound marks).
  fileprivate var isMark: Bool {
    properties.canonicalCombiningClass != .notReordered || properties.generalCategory == .nonspacingMark
      || value == 0xFF9E || value == 0xFF9F
  }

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
