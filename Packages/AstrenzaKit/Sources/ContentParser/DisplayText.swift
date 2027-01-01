import NostrKit

/// One piece of the text a row draws: a part's kind and the text left of it. Neighbouring text is one piece.
public struct DisplayPart: Hashable, Sendable {
  public let kind: ContentPart.Kind
  /// As written: how a link or a reference is shortened is the row's.
  public var text: String
}

/// A stretch of the text a row draws, or the card that stands between two.
public enum DisplayBlock: Hashable, Sendable {
  case text([DisplayPart])
  case quote(PostName)
}

extension NoteContent {
  /// The text a row measures (decision 0002, "Content parser"), in pieces: the content without its media URLs, which
  /// become boxes, and without the references that became quote cards. One of those that stands alone between spaces
  /// or line ends takes one space with it, the one before it when no earlier one took that, else the one after, so words
  /// around it keep one space between them. The ends are trimmed, and a run of text with no break opportunity longer
  /// than `unbrokenBytes` is cut with an ellipsis.
  public var displayParts: [DisplayPart] { finished(stretches().reduce(into: []) { append($1.parts, to: &$0) }) }

  /// `displayParts` cut where a quote card's reference stood, when words follow it: what a row draws that shows the card
  /// in its place. One block for any other text, and none for an empty one. A quote with nothing after it, or only a tag
  /// to name it, is in no block: its card stands last. Nor is one with punctuation alone after it, which says nothing
  /// under a card and stays with the words before; between two cards it is left out.
  public var displayBlocks: [DisplayBlock] {
    var stretches = stretches()
    var closing: [DisplayPart]?
    while stretches.count > 1, let last = stretches.last, !Self.hasWords(last.parts) {
      stretches.removeLast()
      closing = closing ?? last.parts
    }
    if let closing { append(closing, to: &stretches[stretches.count - 1].parts) }
    return stretches.flatMap { stretch -> [DisplayBlock] in
      guard let quote = stretch.quote else { return blocks(stretch.parts) }
      return [.quote(quote)] + (Self.hasWords(stretch.parts) ? blocks(stretch.parts) : [])
    }
  }

  private func blocks(_ parts: [DisplayPart]) -> [DisplayBlock] {
    let shown = finished(parts)
    return shown.isEmpty ? [] : [.text(shown)]
  }

  /// What is shown of the text, untrimmed, up to the first quote card's reference and from each of them on, with the post
  /// of the reference it follows.
  private func stretches() -> [(quote: PostName?, parts: [DisplayPart])] {
    let removed = rangesShownElsewhere()
    var next = removed.startIndex
    var stretches: [(quote: PostName?, parts: [DisplayPart])] = [(nil, [])]
    for part in parts {
      if case .reference(let reference) = part.kind, reference.isQuoteCard {
        stretches.append((reference.entity.post, []))
      }
      let last = stretches.count - 1
      var lower = part.range.lowerBound
      let upper = part.range.upperBound
      // What the removed ranges leave of the part: all of it, nothing, or a text without a space at an end.
      while next < removed.endIndex, removed[next].lowerBound < upper {
        append(text[lower..<max(lower, removed[next].lowerBound)], as: part.kind, to: &stretches[last].parts)
        lower = min(upper, removed[next].upperBound)
        guard removed[next].upperBound <= upper else { break }
        next += 1
      }
      append(text[lower..<upper], as: part.kind, to: &stretches[last].parts)
    }
    return stretches
  }

  /// Whether `parts` hold more than spaces and punctuation: a link, an emoji and a hashtag say something too.
  private static func hasWords(_ parts: [DisplayPart]) -> Bool {
    parts.contains { part in
      part.kind != .text
        || part.text.contains { character in
          !character.isWhitespace && !character.isPunctuation
            && !character.unicodeScalars.allSatisfy(\.properties.isDefaultIgnorableCodePoint)
        }
    }
  }

  /// `parts` without whitespace at the ends, and with every unbroken run cut.
  private func finished(_ parts: [DisplayPart]) -> [DisplayPart] {
    var shown = parts
    Self.trimEnds(&shown)
    for index in shown.indices where shown[index].kind == .text {
      shown[index].text = Self.cuttingUnbrokenRuns(shown[index].text, bytes: limits.unbrokenBytes)
    }
    return shown
  }

  /// `displayParts` as one string, every part as written.
  public var displayText: String { displayParts.map(\.text).joined() }

  /// The ranges of the media URLs and the quote cards' references, each with the space it takes, in order.
  private func rangesShownElsewhere() -> [Range<String.Index>] {
    var removed: [Range<String.Index>] = []
    var taken: String.Index?
    for part in parts where Self.isShownElsewhere(part.kind) {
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
    return removed
  }

  private static func isShownElsewhere(_ kind: ContentPart.Kind) -> Bool {
    switch kind {
    case .url(let link): link.isMedia
    case .reference(let reference): reference.isQuoteCard
    case .text, .hashtag, .emoji: false
    }
  }

  private func append(_ parts: [DisplayPart], to shown: inout [DisplayPart]) {
    for part in parts { append(part.text[...], as: part.kind, to: &shown) }
  }

  private func append(_ piece: Substring, as kind: ContentPart.Kind, to shown: inout [DisplayPart]) {
    guard !piece.isEmpty else { return }
    if kind == .text, shown.last?.kind == .text {
      shown[shown.count - 1].text += piece
    } else {
      shown.append(DisplayPart(kind: kind, text: String(piece)))
    }
  }

  /// Leaves no whitespace at either end: a text of nothing else goes, and the next one is trimmed.
  private static func trimEnds(_ shown: inout [DisplayPart]) {
    let isSpace: (Unicode.Scalar) -> Bool = { $0.properties.isWhitespace }
    while let first = shown.first, first.kind == .text {
      let scalars = first.text.unicodeScalars
      guard let start = scalars.firstIndex(where: { !isSpace($0) }) else {
        shown.removeFirst()
        continue
      }
      shown[0].text = String(scalars[start...])
      break
    }
    while let last = shown.last, last.kind == .text {
      let scalars = last.text.unicodeScalars
      guard let end = scalars.lastIndex(where: { !isSpace($0) }) else {
        shown.removeLast()
        continue
      }
      shown[shown.count - 1].text = String(scalars[...end])
      break
    }
  }

  /// A space that is not a line break.
  static func isSpace(_ character: Character) -> Bool { character.isWhitespace && !character.isNewline }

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
