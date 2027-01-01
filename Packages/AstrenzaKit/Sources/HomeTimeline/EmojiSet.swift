import NostrKit

/// A set of custom emoji by anybody (NIP-51, kind 30030).
public struct EmojiSet: Hashable, Sendable, Identifiable {
  public let address: EventCoordinate
  /// On one line, and short: it is by anybody. Nil without a name.
  public let title: String?
  /// Each picture once, and no more than `EmojiLists.maximumInSet`.
  public let emoji: [ReactionEmoji]
  public var id: EventCoordinate { address }

  static let maximumTitle = 60

  public init(_ event: Event, loadable: (String) -> Bool = { _ in true }) {
    let address = EmojiLists.address(of: event)
    self.address = address
    let title = ["title", "name"].lazy.compactMap { name in event.tags.first { $0.name == name }?.value }.first
    self.title = Self.line(title ?? address.identifier)
    emoji = Self.emoji(of: event, in: address, most: EmojiLists.maximumInSet, loadable: loadable)
  }

  /// What a set is called that is not here: the end of its address.
  public static func title(of address: EventCoordinate) -> String? { line(address.identifier) }

  static func emoji(
    of event: Event?, in address: EventCoordinate?, most: Int, loadable: (String) -> Bool
  ) -> [ReactionEmoji] {
    var seen: Set<ReactionEmoji> = []
    var found: [ReactionEmoji] = []
    for var custom in event?.customEmoji ?? [] where found.count < most && loadable(custom.imageURL) {
      custom.setAddress = address ?? custom.setAddress
      let emoji = ReactionEmoji(custom)
      if seen.insert(emoji).inserted { found.append(emoji) }
    }
    return found
  }

  private static func line(_ text: String) -> String? {
    let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.isEmpty ? nil : String(words.prefix(maximumTitle))
  }
}
