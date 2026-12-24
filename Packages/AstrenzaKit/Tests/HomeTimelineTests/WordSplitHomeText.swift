import NostrKit
import ResolverCore

@testable import HomeTimeline

/// A reference implementation of the home row's content rules that splits the content into words at spaces and line
/// breaks: a word that starts with `http://` or `https://` is a URL, and a `nostr:` URI is found anywhere. The
/// differential test compares the parser with it, so every row the parser shows differently is a listed case.
struct WordSplitHomeText {
  static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic"]
  static let videoExtensions: Set<String> = ["mp4", "mov", "webm", "m4v", "m3u8"]

  var text = ""
  var media: [HomeMedia] = []
  var link: String?
  var quote: EventID?

  init(event: Event) {
    var seen = Set<String>()
    text = event.content.split(separator: "\n", omittingEmptySubsequences: false)
      .map { keptWords(of: $0, event: event, seen: &seen) }
      .joined(separator: "\n").trimmingWhitespace()
    for attachment in event.mediaAttachments where seen.insert(attachment.url).inserted && Self.isWebURL(attachment.url)
    {
      media.append(
        Self.media(attachment.url, attachment: attachment, isVideo: Self.isVideo(attachment.url, attachment)))
    }
    quote =
      event.quotes.lazy.compactMap { quote -> EventID? in
        if case .event(let id, _, _) = quote { return id }
        return nil
      }.first
    if quote == nil {
      quote =
        WordSplitReferences.find(in: event.content).lazy.compactMap { reference -> EventID? in
          switch reference.entity {
          case .note(let id): id
          case .nevent(let pointer): pointer.id
          default: nil
          }
        }.first
    }
  }

  /// The line without its media URLs, which become boxes (each URL once); the first other link is kept as the link.
  private mutating func keptWords(of line: Substring, event: Event, seen: inout Set<String>) -> String {
    var words: [Substring] = []
    for word in line.split(separator: " ", omittingEmptySubsequences: false) {
      let token = String(word)
      if Self.isWebURL(token), let media = Self.media(token, event: event) {
        if seen.insert(token).inserted { self.media.append(media) }
        continue
      }
      if Self.isWebURL(token), link == nil { link = token }
      words.append(word)
    }
    return words.joined(separator: " ")
  }

  static func isWebURL(_ token: String) -> Bool {
    token.hasPrefix("https://") || token.hasPrefix("http://")
  }

  /// A media box for a URL with an `imeta` entry or a media file extension; `nil` for any other link.
  static func media(_ url: String, event: Event) -> HomeMedia? {
    let attachment = event.mediaAttachment(for: url)
    let mime = attachment?.mimeType ?? ""
    let isMedia =
      attachment != nil || mime.hasPrefix("image/") || mime.hasPrefix("video/")
      || imageExtensions.contains(pathExtension(url)) || videoExtensions.contains(pathExtension(url))
    guard isMedia else { return nil }
    return media(url, attachment: attachment, isVideo: isVideo(url, attachment))
  }

  static func media(_ url: String, attachment: MediaAttachment?, isVideo: Bool) -> HomeMedia {
    let dimensions = attachment?.dimensions
    return HomeMedia(
      url: url, isVideo: isVideo, width: dimensions?.width, height: dimensions?.height, alt: attachment?.alt,
      blurhash: attachment?.blurhash.flatMap(Blurhash.init))
  }

  static func isVideo(_ url: String, _ attachment: MediaAttachment?) -> Bool {
    if let mime = attachment?.mimeType, !mime.isEmpty { return mime.hasPrefix("video/") }
    return videoExtensions.contains(pathExtension(url))
  }

  /// The lowercased extension of the URL's path (before any query or fragment).
  static func pathExtension(_ url: String) -> String {
    let path = url.split(separator: "?", maxSplits: 1).first.map { $0.split(separator: "#", maxSplits: 1) }?.first
    guard let path, let dot = path.lastIndex(of: "."), !path[dot...].contains("/") else { return "" }
    return path[path.index(after: dot)...].lowercased()
  }
}

extension String {
  fileprivate func trimmingWhitespace() -> String {
    let scalars = unicodeScalars
    let isSpace: (Unicode.Scalar) -> Bool = { $0.properties.isWhitespace }
    guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) })
    else { return "" }
    return String(scalars[first...last])
  }
}

/// A reference implementation of a text's emoji runs: each colon may open a shortcode, scanned up to the next colon.
enum WordSplitEmojiText {
  static func runs(_ text: String, emoji: [String: String]) -> [HomeTextRun] {
    guard !emoji.isEmpty, text.contains(":") else { return text.isEmpty ? [] : [.text(text)] }
    var runs: [HomeTextRun] = []
    var plain = ""
    var drawn = 0
    var distinct = Set<String>()
    var rest = text[...]
    while drawn < HomeEmojiText.maximumDrawn, let colon = rest.firstIndex(of: ":") {
      let afterColon = rest.index(after: colon)
      let candidate = rest[afterColon...].prefix { $0 != ":" && CustomEmoji.isValidShortcode(String($0)) }
      let close = candidate.endIndex
      let shortcode = String(candidate)
      if !candidate.isEmpty, close < rest.endIndex, rest[close] == ":", let url = emoji[shortcode],
        distinct.contains(shortcode) || distinct.count < HomeEmojiText.maximumDistinct
      {
        distinct.insert(shortcode)
        plain += rest[..<colon]
        if !plain.isEmpty { runs.append(.text(plain)) }
        plain = ""
        runs.append(.emoji(shortcode: shortcode, url: url))
        drawn += 1
        rest = rest[rest.index(after: close)...]
      } else {
        plain += rest[...colon]
        rest = rest[afterColon...]
      }
    }
    plain += rest
    if !plain.isEmpty { runs.append(.text(plain)) }
    return runs
  }
}

/// A reference implementation of finding `nostr:` URIs in text: a scheme (any case) anywhere, then bech32 characters
/// that decode; a doubled scheme yields the inner URI.
enum WordSplitReferences {
  struct Reference {
    var range: Range<String.Index>
    var entity: NIP19Entity
  }

  static func find(in text: String) -> [Reference] {
    let utf8 = text.utf8
    let schemeBytes = Array("nostr:".utf8)
    var references: [Reference] = []
    var index = utf8.startIndex
    while index < utf8.endIndex {
      guard let afterScheme = matchScheme(utf8, at: index, schemeBytes) else {
        index = utf8.index(after: index)
        continue
      }
      var end = afterScheme
      while end < utf8.endIndex, isBech32Character(utf8[end]) { end = utf8.index(after: end) }
      if end > afterScheme, let entity = try? NIP19Entity(bech32: String(text[afterScheme..<end])) {
        references.append(Reference(range: index..<end, entity: entity))
        index = end
      } else {
        index = afterScheme
      }
    }
    return references
  }

  private static func matchScheme(_ utf8: String.UTF8View, at index: String.Index, _ scheme: [UInt8]) -> String.Index? {
    var current = index
    for expected in scheme {
      guard current < utf8.endIndex else { return nil }
      let byte = utf8[current]
      let lowered = (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
      guard lowered == expected else { return nil }
      current = utf8.index(after: current)
    }
    return current
  }

  private static func isBech32Character(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
      || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
  }
}
