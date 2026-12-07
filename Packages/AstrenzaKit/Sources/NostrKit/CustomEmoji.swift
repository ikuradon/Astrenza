/// A NIP-30 custom emoji from an `emoji` tag: `["emoji", <shortcode>, <image URL>, <emoji set address>]`.
public struct CustomEmoji: Hashable, Sendable {
  /// Letters, digits, hyphens and underscores only.
  public var shortcode: String
  public var imageURL: String
  /// The kind 30030 emoji set the emoji belongs to, when given and readable.
  public var setAddress: EventCoordinate?

  public init?(tag: Tag) {
    guard tag.name == "emoji", let shortcode = tag.value, Self.isValidShortcode(shortcode), let url = tag[2],
      !url.isEmpty
    else { return nil }
    self.shortcode = shortcode
    imageURL = url
    setAddress = tag[3].flatMap(EventCoordinate.init)
  }

  public static func isValidShortcode(_ shortcode: String) -> Bool {
    !shortcode.isEmpty
      && shortcode.utf8.allSatisfy { byte in
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
          || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
          || byte == UInt8(ascii: "_")
      }
  }
}

extension Event {
  /// The NIP-30 custom emoji of this event; invalid tags are skipped.
  public var customEmoji: [CustomEmoji] { tags.compactMap(CustomEmoji.init(tag:)) }

  /// Custom emoji by shortcode; the first tag for a shortcode wins.
  public var customEmojiByShortcode: [String: CustomEmoji] {
    customEmoji.reduce(into: [:]) { result, emoji in
      if result[emoji.shortcode] == nil { result[emoji.shortcode] = emoji }
    }
  }
}
