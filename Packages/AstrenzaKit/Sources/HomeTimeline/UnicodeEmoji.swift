import Foundation
import NostrKit

/// The emoji of Unicode to choose from, in their kinds, and the names a search knows them by, as Unicode collects them
/// (CLDR): `Unicode.Scalar` has names of single signs only, and none in Japanese. Skin tones are not among them.
public struct UnicodeEmoji: Sendable {
  /// In the order they stand in.
  public enum Kind: String, CaseIterable, Sendable {
    case smileys, people, animals, food, activities, travel, objects, symbols, flags
  }

  /// Some that people react with, the heart first.
  public static let common: [ReactionEmoji] = [
    "❤️", "👍", "🤙", "🎉", "😂", "🤣", "😍",
    "🥰", "😭", "😢", "😮", "🤔", "👀", "🙏",
    "👏", "🙌", "💪", "🔥", "💯", "✨", "💜",
  ].compactMap { ReactionEmoji($0) }

  private struct Named {
    let emoji: ReactionEmoji
    /// Its own first.
    let english: [String]
    let japanese: [String]
  }

  private var all: [Named] = []
  private var kinds: [Kind: [ReactionEmoji]] = [:]

  /// `file`: as `scripts/emoji_list.py` writes it. What this system does not know as one emoji is left out.
  public init(file: String) {
    var kind: Kind?
    for line in file.split(separator: "\n") {
      // With the space: one emoji begins with a number sign.
      if line.hasPrefix("# ") {
        kind = Kind(rawValue: String(line.dropFirst(2)))
        continue
      }
      let parts = line.split(separator: "\t")
      guard let kind, parts.count == 3, parts[0].count == 1, let emoji = ReactionEmoji(String(parts[0])) else {
        continue
      }
      all.append(
        Named(
          emoji: emoji, english: parts[1].split(separator: "|").map { Self.plain($0) },
          japanese: parts[2].split(separator: "|").map { Self.inKatakana($0) }))
      kinds[kind, default: []].append(emoji)
    }
  }

  public func emoji(of kind: Kind) -> [ReactionEmoji] { kinds[kind] ?? [] }

  /// The emoji with a name for each word of `text`, the English names for Latin letters and the Japanese ones for any
  /// other: those that are called just that first, then those whose own name begins with it, then the same of the words
  /// they are also known by, then those that have it further on.
  public func matching(_ text: String, most: Int) -> [ReactionEmoji] {
    let plain = Self.plain(text[...])
    let isEnglish = plain.utf8.allSatisfy { $0 < 0x80 }
    let words = (isEnglish ? plain : Self.inKatakana(text[...])).split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return [] }
    var found: [[ReactionEmoji]] = Array(repeating: [], count: 5)
    for named in all {
      let names = isEnglish ? named.english : named.japanese
      var worst = 0
      for word in words {
        guard let place = Self.place(of: word, in: names, beginsWords: isEnglish) else {
          worst = found.count
          break
        }
        worst = max(worst, place)
      }
      if worst < found.count { found[worst].append(named.emoji) }
    }
    return Array(found.joined().prefix(most))
  }

  /// The best place a word has among the names of one emoji; nil when none has it.
  private static func place(of word: String, in names: [String], beginsWords: Bool) -> Int? {
    var best: Int?
    for (number, name) in names.enumerated() {
      let place: Int
      if name.hasPrefix(word) {
        place = (number == 0 ? 0 : 2) + (name == word ? 0 : 1)
      } else if beginsWords ? hasWord(name, beginningWith: word) : name.contains(word) {
        place = 4
      } else {
        continue
      }
      best = min(best ?? place, place)
      if best == 0 { break }
    }
    return best
  }

  /// "red" is in "infrared" only by chance. No space tells the words of a Japanese name apart.
  private static func hasWord(_ name: String, beginningWith word: String) -> Bool {
    var rest = name[...]
    while let separator = rest.firstIndex(where: { " -:([“\"".contains($0) }) {
      rest = rest[rest.index(after: separator)...]
      if rest.hasPrefix(word) { return true }
    }
    return false
  }

  /// In small letters without accents: "Türkiye" and "piñata" are found as most people type them.
  private static func plain(_ text: Substring) -> String {
    text.utf8.allSatisfy { $0 < 0x80 }
      ? text.lowercased() : text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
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
