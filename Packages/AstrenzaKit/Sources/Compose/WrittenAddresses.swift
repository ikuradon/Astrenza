/// Where addresses and keys stand in a text that is no post yet, also those this app makes no link of: a web address with
/// Japanese in it, one without `https://`, a person's, a relay's, a key, an invoice. Found generously: what is taken for
/// one by mistake only keeps its letters, while an address with other letters leads nowhere.
struct WrittenAddresses {
  private let text: String
  /// In their order, none in another.
  private(set) var ranges: [Range<String.Index>] = []

  init(in text: String) {
    self.text = text
    var index = text.startIndex
    while index < text.endIndex {
      var next = text.index(after: index)
      let isAddress: Bool
      if Self.isPlain(text[index]) {
        let word = text[index...].prefix(while: Self.isPlain)
        // Every key, id and invoice is longer than words are, and has a digit.
        isAddress = word.utf8.count > 24 && word.contains(where: \.isNumber)
        next = word.endIndex
      } else {
        isAddress = isScheme(at: index) || isHost(at: index)
      }
      if isAddress {
        let start = start(before: index)
        next = end(from: index)
        ranges.append(start..<next)
      }
      index = next
    }
  }

  private func isScheme(at index: String.Index) -> Bool {
    guard index > text.startIndex, Self.isPlain(text[text.index(before: index)]) else { return false }
    return text[index...].hasPrefix("://")
  }

  /// The full stop in "example.com": letters right behind it, and not those of the next sentence ("end.Next").
  private func isHost(at index: String.Index) -> Bool {
    guard text[index] == ".", index > text.startIndex else { return false }
    let before = text[text.index(before: index)]
    let after = text[text.index(after: index)...].prefix(2)
    guard Self.isPlain(before) || Self.isOtherLetter(before), let first = after.first, let second = after.last else {
      return false
    }
    return after.count == 2 && after.allSatisfy { Self.isPlain($0) && $0.isLetter }
      && !(first.isUppercase && second.isLowercase)
  }

  /// Letters of other scripts are part of it where a sign of an address stands before them: "ann@例え.example", but not
  /// "これはexample.com".
  private func start(before index: String.Index) -> String.Index {
    let limit = ranges.last?.upperBound ?? text.startIndex
    var start = index
    while true {
      start = back(from: start, to: limit) { Self.isPlain($0) || Self.signs.contains($0) }
      let name = back(from: start, to: limit, while: Self.isOtherLetter)
      guard name < start, name > limit, Self.signs.contains(text[text.index(before: name)]) else { return start }
      start = name
    }
  }

  private func back(
    from index: String.Index, to limit: String.Index, while isPart: (Character) -> Bool
  ) -> String.Index {
    var index = index
    while index > limit, case let before = text.index(before: index), isPart(text[before]) { index = before }
    return index
  }

  /// Up to a space. Words that are written without one end it, "https://example.com/aを見て", where no sign of an address
  /// stands before them ("/写真") or behind them ("写真.jpg").
  private func end(from index: String.Index) -> String.Index {
    var end = index
    while end < text.endIndex {
      let character = text[end]
      if character.isASCII {
        if character.isWhitespace || "\"<>".contains(character) { break }
        end = text.index(after: end)
      } else if Self.isOfWordsWithSpaces(character) {
        end = text.index(after: end)
      } else {
        let rest = text[end...].prefix { !$0.isASCII && !$0.isWhitespace && !LetterStyle.isStyled($0) }
        let goesOn = rest.endIndex < text.endIndex && Self.signs.contains(text[rest.endIndex])
        let begins = Self.isOtherLetter(character) && Self.signs.contains(text[text.index(before: end)])
        guard !rest.isEmpty, goesOn || begins else { break }
        end = rest.endIndex
      }
    }
    return end
  }

  /// What an address has between its words.
  private static let signs: Set<Character> = [
    "/", ".", "_", "-", "?", "=", "&", "#", "%", "~", "+", ":", "@",
  ]

  private static func isPlain(_ character: Character) -> Bool {
    character.isASCII && (character.isLetter || character.isNumber)
  }

  /// Not one that only looks otherwise: that is no address any more, and is to be made plain again.
  private static func isOtherLetter(_ character: Character) -> Bool {
    !character.isASCII && (character.isLetter || character.isNumber) && !LetterStyle.isStyled(character)
  }

  /// Latin with something on it, Greek and Cyrillic: a space ends their words, so nothing else follows an address.
  private static func isOfWordsWithSpaces(_ character: Character) -> Bool {
    guard isOtherLetter(character), let scalar = character.unicodeScalars.first else { return false }
    return scalar.value < 0x530 || (0x1E00..<0x2000).contains(scalar.value)
  }
}
