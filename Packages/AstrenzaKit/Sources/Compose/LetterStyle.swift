import ContentParser
import NostrKit

/// Latin letters and digits that look otherwise, for apps that show a post without bold text: characters of their own in
/// Unicode, most of them its Mathematical Alphanumeric Symbols. Only styles whose every letter Unicode's compatibility
/// forms fold back to the plain one (NFKC), as the mutes and the search do: a word written so is still that word.
public enum LetterStyle: Hashable, Sendable, CaseIterable {
  case bold, italic, boldItalic, serifBold, serifItalic, script, fraktur, doubleStruck, monospace, circled, wide

  /// Its "A", its "a" and its "0", which the others follow; without a "0" it has no digits.
  private struct Starts {
    let capital: UInt32
    let small: UInt32
    var digit: UInt32?
  }

  private var starts: Starts {
    switch self {
    case .bold: Starts(capital: 0x1D5D4, small: 0x1D5EE, digit: 0x1D7EC)
    case .italic: Starts(capital: 0x1D608, small: 0x1D622)
    case .boldItalic: Starts(capital: 0x1D63C, small: 0x1D656)
    case .serifBold: Starts(capital: 0x1D400, small: 0x1D41A, digit: 0x1D7CE)
    case .serifItalic: Starts(capital: 0x1D434, small: 0x1D44E)
    case .script: Starts(capital: 0x1D4D0, small: 0x1D4EA)
    case .fraktur: Starts(capital: 0x1D56C, small: 0x1D586)
    case .doubleStruck: Starts(capital: 0x1D538, small: 0x1D552, digit: 0x1D7D8)
    case .monospace: Starts(capital: 0x1D670, small: 0x1D68A, digit: 0x1D7F6)
    case .circled: Starts(capital: 0x24B6, small: 0x24D0, digit: 0x245F)
    case .wide: Starts(capital: 0xFF21, small: 0xFF41, digit: 0xFF10)
    }
  }

  /// Those Unicode had before, which left a hole among the others.
  private var elsewhere: [Unicode.Scalar: Unicode.Scalar] {
    switch self {
    case .serifItalic: ["h": "\u{210E}"]
    case .doubleStruck:
      [
        "C": "\u{2102}", "H": "\u{210D}", "N": "\u{2115}", "P": "\u{2119}", "Q": "\u{211A}", "R": "\u{211D}",
        "Z": "\u{2124}",
      ]
    case .circled: ["0": "\u{24EA}"]
    default: [:]
    }
  }

  private func letter(for plain: Unicode.Scalar) -> Unicode.Scalar? {
    if let other = elsewhere[plain] { return other }
    let starts = starts
    return switch plain {
    case "A"..."Z": Unicode.Scalar(starts.capital + plain.value - 0x41)
    case "a"..."z": Unicode.Scalar(starts.small + plain.value - 0x61)
    case "0"..."9": starts.digit.flatMap { Unicode.Scalar($0 + plain.value - 0x30) }
    default: nil
    }
  }

  private static let plain = Array(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789".unicodeScalars)
  /// The plain letter of each styled one, and of itself.
  private static let plainLetters: [Unicode.Scalar: Unicode.Scalar] = {
    var letters = Dictionary(uniqueKeysWithValues: plain.map { ($0, $0) })
    for style in allCases {
      for letter in plain { style.letter(for: letter).map { letters[$0] = letter } }
    }
    return letters
  }()

  /// The plain letter or digit a character is, whatever its style. Not one with something on it, such as the "1" of an
  /// emoji of a key.
  private static func plainLetter(of character: Character) -> Unicode.Scalar? {
    let scalars = character.unicodeScalars
    return scalars.count == 1 ? scalars.first.flatMap { plainLetters[$0] } : nil
  }

  /// The letters of `text` in `style`, whatever they were in before; nil: plain ones. A letter the style does not have is
  /// plain.
  public static func write(_ text: some StringProtocol, in style: LetterStyle?) -> String {
    var written = ""
    for character in text {
      guard let plain = plainLetter(of: character) else {
        written.append(character)
        continue
      }
      written.unicodeScalars.append(style?.letter(for: plain) ?? plain)
    }
    return written
  }

  /// The first word a style changes, plain and short; nil: there is none.
  static func sample(of text: some StringProtocol) -> String? {
    let start = text.drop { plainLetter(of: $0) == nil }
    let word = start.prefix { plainLetter(of: $0) != nil }.prefix(8)
    return word.isEmpty ? nil : write(word, in: nil)
  }
}

extension PostDraft {
  /// What stands in `range` with its letters in `style`; nil: plain ones. Links, addresses, the names of people who were
  /// picked, hashtags and custom emoji stay as they are, `own` beside those of the draft: with other letters they would be
  /// none. So does whatever looks like a key: a private one would not be found any more when the post goes out.
  public func letters(in range: Range<String.Index>, as style: LetterStyle?, own: [CustomEmoji] = []) -> String {
    pieces(of: range, own).reduce(into: "") { written, piece in
      written += piece.isFixed ? String(text[piece.range]) : LetterStyle.write(text[piece.range], in: style)
    }
  }

  /// The first word in `range` a style changes, to show each style on it; nil: none does.
  public func letterSample(in range: Range<String.Index>, own: [CustomEmoji] = []) -> String? {
    guard LetterStyle.sample(of: text[range]) != nil else { return nil }
    return pieces(of: range, own).lazy.filter { !$0.isFixed }.compactMap { LetterStyle.sample(of: text[$0.range]) }
      .first
  }

  /// `range` cut where something begins or ends that stays as it is.
  private func pieces(
    of range: Range<String.Index>, _ own: [CustomEmoji]
  ) -> [(range: Range<String.Index>, isFixed: Bool)] {
    var pieces: [(range: Range<String.Index>, isFixed: Bool)] = []
    var index = range.lowerBound
    for kept in fixed(own) where kept.upperBound > index && kept.lowerBound < range.upperBound {
      if kept.lowerBound > index { pieces.append((index..<kept.lowerBound, false)) }
      let end = min(kept.upperBound, range.upperBound)
      pieces.append((max(kept.lowerBound, index)..<end, true))
      index = end
    }
    if index < range.upperBound { pieces.append((index..<range.upperBound, false)) }
    return pieces
  }

  /// In their order. Some may lie in others.
  private func fixed(_ own: [CustomEmoji]) -> [Range<String.Index>] {
    let named = Dictionary((emoji + own).map { ($0.shortcode, $0.imageURL) }, uniquingKeysWith: { first, _ in first })
    // All of them, also those past what a post may have: it may get shorter.
    let limits = ContentLimits(contentBytes: 1 << 20, tokens: 1 << 20, emojiDrawn: 1 << 20, emojiDistinct: 1 << 20)
    let parts = DraftTags.content(of: text, emoji: named, media: [], limits: limits).parts
      .filter { $0.kind != .text }.map(\.range)
    return (parts + places.map(\.range) + keys).sorted {
      ($0.lowerBound, $1.upperBound) < ($1.lowerBound, $0.upperBound)
    }
  }

  /// Words that are a key or an address (NIP-19) without `nostr:`, or have one in them.
  private var keys: [Range<String.Index>] {
    let prefixes = ["nsec1", "ncryptsec1", "npub1", "nprofile1", "note1", "nevent1", "naddr1"]
    return text.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.filter { word in
      guard word.utf8.count > 24 else { return false }
      let word = word.lowercased()
      return prefixes.contains { word.contains($0) }
    }.map { $0.startIndex..<$0.endIndex }
  }
}
