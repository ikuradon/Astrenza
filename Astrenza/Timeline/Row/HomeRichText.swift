import AstrenzaDesign
import HTTPFetch
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import UIKit

/// A text of `HomeTextRun`s as one `Text`, so it lays out as one paragraph: custom emoji are `EmojiGlyph`s, and links,
/// people, notes and hashtags have the accent colour. Those a tap opens are links of the attributed text
/// (`HomeTextLink`), so the row needs no gesture of its own. `isPlain`: without a picture or a colour (`PlainPost`).
@MainActor
enum HomeRichText {
  static func text(
    _ runs: [HomeTextRun], names: [PublicKey: String] = [:], style: UIFont.TextStyle, size: DynamicTypeSize,
    isPlain: Bool = false, picture: (String) -> DecodedImage?
  ) -> Text {
    var parts: [Text] = []
    var words = AttributedString()
    for run in runs {
      if case .emoji(let shortcode, let url) = run, !isPlain {
        if !words.characters.isEmpty { parts.append(Text(words)) }
        words = AttributedString()
        let person = CustomEmoji.person(named: shortcode)
        // Somebody's picture is kept as their avatar.
        let loaded = person.flatMap { _ in ResolverDisplay.shared.image(url, .avatar) } ?? picture(url)
        parts.append(EmojiGlyph.text(url: url, picture: loaded, person: person, style: style, size: size))
      } else {
        words += attributed(run, names: names, isPlain: isPlain)
      }
    }
    if !words.characters.isEmpty { parts.append(Text(words)) }
    return joined(parts[...])
  }

  /// The words of a run, of an emoji too where no picture is drawn.
  static func attributed(_ run: HomeTextRun, names: [PublicKey: String], isPlain: Bool) -> AttributedString {
    var words = AttributedString(label(run, names: names))
    switch run {
    case .text, .emoji: return words
    case .link, .mention, .note, .hashtag: words.link = HomeTextLink.url(of: run)
    }
    words.swiftUI.foregroundColor = isPlain ? .primary : .appAccent
    if isPlain { words.swiftUI.underlineStyle = .single }
    return words
  }

  /// What a run says: a person's stored name after an `@`, else their short key.
  static func label(_ run: HomeTextRun, names: [PublicKey: String]) -> String {
    switch run {
    case .text(let text), .hashtag(let text): text
    case .emoji(let shortcode, _): ":\(shortcode):"
    case .link(let label, _): label
    case .mention(let key): "@" + (names[key].flatMap { $0.isEmpty ? nil : $0 } ?? HomeKeyLabel.short(key))
    case .note(let post, _): HomeKeyLabel.short(post)
    }
  }

  /// The parts as one `Text`, joined as a balanced tree. Not one after the other: each join nests the text so far one
  /// level deeper, and SwiftUI resolves the nesting recursively, so a text of a few thousand runs overflowed the
  /// stack.
  static func joined(_ parts: ArraySlice<Text>) -> Text {
    guard parts.count > 1 else { return parts.first ?? Text(verbatim: "") }
    let middle = parts.startIndex + parts.count / 2
    return Text("\(joined(parts[..<middle]))\(joined(parts[middle...]))")
  }
}

/// What a tap on a part of a text opens. The links inside the app are `nostr:` URIs (NIP-21), and `hashtag:` ones, which
/// no NIP has.
enum HomeTextLink: Equatable {
  case web(URL)
  case author(PublicKey)
  /// With where its address says it is.
  case note(PostName, NoteHints)
  /// In lower case, as its tag is written (NIP-24).
  case hashtag(String)

  private static let hashtagScheme = "hashtag"

  static func url(of run: HomeTextRun) -> URL? {
    switch run {
    case .link(_, let url): URL(string: url)
    case .mention(let key): (try? NostrURI.uri(for: .npub(key))).flatMap(URL.init(string:))
    case .note(let post, let hints): (try? NostrURI.uri(for: entity(of: post, hints))).flatMap(URL.init(string:))
    case .hashtag(let text):
      // Written with either number sign.
      text.dropFirst().lowercased().addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        .flatMap { URL(string: "\(hashtagScheme):\($0)") }
    case .text, .emoji: nil
    }
  }

  private static func entity(of post: PostName, _ hints: NoteHints) -> NIP19Entity {
    switch post {
    case .id(let id) where hints == NoteHints(): .note(id)
    case .id(let id): .nevent(EventPointer(id: id, relays: hints.explicit, author: hints.author))
    case .address(let address): .naddr(AddressPointer(coordinate: address, relays: hints.explicit))
    }
  }

  /// `nil` for anything else: a text is anyone's, so no other scheme reaches another app.
  init?(_ url: URL) {
    switch url.scheme?.lowercased() {
    case "http", "https":
      self = .web(url)
    case "nostr":
      guard let entity = try? NostrURI.entity(from: url.absoluteString) else { return nil }
      if let post = entity.post {
        self = .note(post, entity.postHints)
      } else if case .npub(let key) = entity {
        self = .author(key)
      } else {
        return nil
      }
    case Self.hashtagScheme:
      let written = url.absoluteString.dropFirst(Self.hashtagScheme.count + 1)
      guard let hashtag = String(written).removingPercentEncoding, !hashtag.isEmpty else { return nil }
      self = .hashtag(hashtag)
    default:
      return nil
    }
  }
}
