extension NoteContent {
  /// The text a row measures (decision 0002, "Content parser"): the content without its media URLs, which become
  /// boxes. A media URL that stands alone between spaces or line ends takes one space with it, the one before it
  /// when no earlier URL took that one, else the one after, so words around it keep one space between them. The ends
  /// are trimmed, and a run with no break opportunity longer than `unbrokenBytes` is cut with an ellipsis.
  public var displayText: String {
    var removed: [Range<String.Index>] = []
    var taken: String.Index?
    for part in parts {
      guard case .url(let link) = part.kind, link.isMedia else { continue }
      let before = part.range.lowerBound > text.startIndex ? text.index(before: part.range.lowerBound) : nil
      let after = part.range.upperBound < text.endIndex ? part.range.upperBound : nil
      let standsAlone =
        (before.map { Self.isSpace(text[$0]) || text[$0].isNewline } ?? true)
        && (after.map { Self.isSpace(text[$0]) || text[$0].isNewline } ?? true)
      var range = part.range
      if standsAlone {
        if let before, Self.isSpace(text[before]), before != taken {
          range = before..<range.upperBound
        } else if let after, Self.isSpace(text[after]) {
          taken = after
          range = range.lowerBound..<text.index(after: after)
        }
      }
      removed.append(range)
    }
    var shown = ""
    var position = text.startIndex
    for range in removed {
      shown += text[position..<range.lowerBound]
      position = range.upperBound
    }
    shown += text[position...]
    return Self.cuttingUnbrokenRuns(Self.trimmingWhitespace(shown), bytes: limits.unbrokenBytes)
  }

  /// A space that is not a line break.
  static func isSpace(_ character: Character) -> Bool { character.isWhitespace && !character.isNewline }

  static func trimmingWhitespace(_ text: String) -> String {
    let scalars = text.unicodeScalars
    let isSpace: (Unicode.Scalar) -> Bool = { $0.properties.isWhitespace }
    guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) })
    else { return "" }
    return String(scalars[first...last])
  }

  /// `text` with every run of characters without a break opportunity (a space, a line break, an East Asian wide
  /// character or an emoji) longer than `bytes` cut there with `…`; the rest of the run is left out. A layout would
  /// wrap such a run anywhere; the cut makes the row's text bounded and the same everywhere.
  static func cuttingUnbrokenRuns(_ text: String, bytes: Int) -> String {
    guard text.utf8.count > bytes else { return text }
    var result = ""
    var run = 0
    var cutting = false
    for character in text {
      if character.isWhitespace || isWide(character) {
        run = 0
        cutting = false
      } else if cutting {
        continue
      } else if run + character.utf8.count > bytes {
        result.append("…")
        cutting = true
        continue
      } else {
        run += character.utf8.count
      }
      result.append(character)
    }
    return result
  }

  /// A character a line may break before or after without a space: East Asian (CJK, kana, half-width katakana, Hangul,
  /// full-width forms) or an emoji shown as one.
  static func isWide(_ character: Character) -> Bool {
    guard let scalar = character.unicodeScalars.first else { return false }
    switch scalar.value {
    case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
      0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFF61...0xFF9F,
      0xFFE0...0xFFE6, 0x20000...0x3FFFD:
      return true
    default:
      return scalar.properties.isEmojiPresentation
    }
  }

  /// A display name cut to `nameBytes` on a character boundary; the name line truncates what does not fit anyway.
  public static func displayName(_ name: String, limits: ContentLimits = .standard) -> String {
    guard name.utf8.count > limits.nameBytes else { return name }
    return String(name[..<ContentScanner.parseEnd(of: name, bytes: limits.nameBytes)])
  }
}
