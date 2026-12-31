import NostrKit

/// The Japanese names of emoji for a search, as Unicode collects them (CLDR), from a file with an emoji on each line, a
/// tab and its names, its own first: `Unicode.Scalar` knows the English ones only.
public struct JapaneseEmojiNames: Sendable {
  private let all: [(emoji: ReactionEmoji, names: [String])]

  public init(file: String) {
    all = file.split(separator: "\n").compactMap { line in
      let parts = line.split(separator: "\t")
      guard parts.count == 2, let emoji = ReactionEmoji(String(parts[0])) else { return nil }
      return (emoji, parts[1].split(separator: "|").map { Self.inKatakana($0) })
    }
  }

  /// The emoji with a name for each word of `text`: those of just that name first, then those whose name begins with
  /// it, then those that have it further on. No space tells the words of a Japanese name apart.
  public func matching(_ text: String, most: Int) -> [ReactionEmoji] {
    let wanted = text.split(whereSeparator: \.isWhitespace).map { Self.inKatakana($0) }
    guard !wanted.isEmpty else { return [] }
    var found: [[ReactionEmoji]] = [[], [], []]
    for (emoji, names) in all {
      let places = wanted.compactMap { word in names.compactMap { Self.place(of: word, in: $0) }.min() }
      if places.count == wanted.count, let place = places.max() { found[place].append(emoji) }
    }
    return Array(found.joined().prefix(most))
  }

  private static func place(of word: String, in name: String) -> Int? {
    if name == word { 0 } else if name.hasPrefix(word) { 1 } else if name.contains(word) { 2 } else { nil }
  }

  /// A word is written in hiragana before it is converted, and Unicode has some in hiragana, others in katakana.
  private static func inKatakana(_ text: Substring) -> String {
    var katakana = String.UnicodeScalarView()
    for scalar in text.lowercased().unicodeScalars {
      let isHiragana = (0x3041...0x3096).contains(scalar.value)
      katakana.append(isHiragana ? Unicode.Scalar(scalar.value + 0x60) ?? scalar : scalar)
    }
    return String(katakana)
  }
}
