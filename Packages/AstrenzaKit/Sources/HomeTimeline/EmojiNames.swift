import NostrKit

/// The emoji to choose from. Those of several signs (flags, families, skin tones) have no name here: they are typed.
public enum EmojiNames {
  /// Some that people react with, the heart first.
  public static let common: [ReactionEmoji] = [
    "❤️", "👍", "🤙", "🎉", "😂", "🤣", "😍",
    "🥰", "😭", "😢", "😮", "🤔", "👀", "🙏",
    "👏", "🙌", "💪", "🔥", "💯", "✨", "💜",
  ].compactMap { ReactionEmoji($0) }

  /// Every emoji of one sign with the words of its Unicode name.
  private static let all: [(emoji: ReactionEmoji, words: [Substring])] = {
    let ranges: [ClosedRange<UInt32>] = [0x203C...0x3299, 0x1F000...0x1FAFF]
    return ranges.joined().compactMap { value in
      // A flag is two letters, and a skin tone is only part of an emoji.
      guard let scalar = Unicode.Scalar(value), scalar.properties.isEmoji, !scalar.properties.isEmojiModifier,
        !(0x1F1E6...0x1F1FF).contains(value), let name = scalar.properties.name,
        let emoji = ReactionEmoji(String(scalar))
      else { return nil }
      return (emoji, name.lowercased().split { $0 == " " || $0 == "-" })
    }
  }()

  /// The emoji whose name has a word for each of `text`'s that begins with it.
  public static func matching(_ text: String, most: Int) -> [ReactionEmoji] {
    let wanted = text.lowercased().split(whereSeparator: \.isWhitespace)
    guard !wanted.isEmpty else { return [] }
    return Array(
      all.lazy.filter { _, words in wanted.allSatisfy { part in words.contains { $0.hasPrefix(part) } } }
        .map(\.emoji).prefix(most))
  }
}
