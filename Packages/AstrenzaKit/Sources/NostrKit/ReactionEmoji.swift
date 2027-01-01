/// What somebody reacts to a post with (NIP-25): the heart, an emoji, or a picture with a name (NIP-30). Two are the same
/// when they look the same: a red heart is the heart, and a picture is itself under any name.
public struct ReactionEmoji: Hashable, Sendable, Identifiable {
  /// As a reaction's content has it: "+", an emoji, or a picture's `:shortcode:`.
  public let content: String
  public let custom: CustomEmoji?

  /// A like without an emoji.
  public static let heart = ReactionEmoji(content: "+", custom: nil)
  /// Bytes one takes at most: an emoji with its modifiers, or a shortcode, which may be somebody's whole key. Its text is
  /// untrusted.
  static let maximumBytes = 128

  private init(content: String, custom: CustomEmoji?) { (self.content, self.custom) = (content, custom) }

  public init(_ custom: CustomEmoji) { self.init(content: ":\(custom.shortcode):", custom: custom) }

  /// The emoji a text begins with; `nil` when it begins with anything else.
  public init?(_ text: String) {
    guard let first = text.first, first.isEmoji, String(first).utf8.count <= Self.maximumBytes else { return nil }
    let emoji = Self.bare(String(first))
    if emoji == "\u{2764}" {
      self = .heart
    } else {
      // A sign that is drawn as text by itself is asked for as a picture.
      let isSign =
        emoji.unicodeScalars.count == 1 && first.unicodeScalars.first?.properties.isEmojiPresentation == false
      self.init(content: isSign ? "\(emoji)\u{FE0F}" : String(first), custom: nil)
    }
  }

  /// What a reaction (kind 7) says; `nil` for another event and for a dislike ("-"). Words, nothing at all, and a picture
  /// that may not be loaded are a like as well: only what can be drawn shows as itself.
  public init?(reaction event: Event, loadable: (String) -> Bool = { _ in true }) {
    guard event.kind == 7, event.content != "-" else { return nil }
    let content = event.content
    guard content.utf8.count <= Self.maximumBytes else {
      self = .heart
      return
    }
    if content.utf8.count > 2, content.hasPrefix(":"), content.hasSuffix(":"),
      let custom = event.customEmojiByShortcode[String(content.dropFirst().dropLast())]
    {
      self = loadable(custom.imageURL) ? ReactionEmoji(custom) : .heart
    } else {
      self = ReactionEmoji(content) ?? .heart
    }
  }

  public var id: String { custom?.imageURL ?? Self.bare(content) }

  /// Without the marks that only ask for the picture of a sign: some clients leave them out.
  private static func bare(_ emoji: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in emoji.unicodeScalars where scalar.value != 0xFE0F { scalars.append(scalar) }
    return String(scalars)
  }

  public static func == (lhs: ReactionEmoji, rhs: ReactionEmoji) -> Bool { lhs.id == rhs.id }
  public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension Character {
  /// Digits and signs that can start a keycap count as emoji in Unicode, and are meant as one only as part of it.
  fileprivate var isEmoji: Bool {
    guard let scalar = unicodeScalars.first else { return false }
    return scalar.properties.isEmojiPresentation
      || (scalar.properties.isEmoji
        && (scalar.value > 0xFF || unicodeScalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 }))
  }
}

extension CustomEmoji {
  /// The `emoji` tag that names it in an event.
  public var tag: Tag {
    Tag(["emoji", shortcode, imageURL] + (setAddress.map { ["\($0)"] } ?? []))
  }
}
