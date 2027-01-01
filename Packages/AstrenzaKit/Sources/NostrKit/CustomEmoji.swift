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

/// Somebody's picture as an emoji: nostter and lumilumi write it as `:npub1…:`, with the picture's address in the tag as
/// for any other.
extension CustomEmoji {
  /// Whose picture an emoji of this name is; nil for every other one.
  public static func person(named shortcode: String) -> PublicKey? {
    // The length of every npub. It is looked at first, since rows ask while they draw.
    guard shortcode.utf8.count == 63, shortcode.utf8.starts(with: "npub1".utf8),
      case .npub(let person)? = try? NIP19Entity(bech32: shortcode)
    else { return nil }
    return person
  }

  public var person: PublicKey? { Self.person(named: shortcode) }

  public init?(pictureOf person: PublicKey, at url: String) {
    guard !url.isEmpty, let shortcode = try? NIP19Entity.npub(person).bech32() else { return nil }
    self.shortcode = shortcode
    imageURL = url
  }

  /// Whose pictures `text` may have, each once. One too many costs a look into the store and gets no tag.
  public static func people(in text: String) -> [PublicKey] {
    var seen: Set<PublicKey> = []
    return text.split(separator: ":").compactMap { person(named: String($0)) }.filter { seen.insert($0).inserted }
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
