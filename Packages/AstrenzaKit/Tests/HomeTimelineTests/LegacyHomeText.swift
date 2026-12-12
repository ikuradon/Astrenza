import NostrKit

@testable import HomeTimeline

/// The home row's content rules that the shared parser replaced, kept unchanged as the reference the differential test
/// compares the parser with.
struct LegacyHomeText {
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
        NostrURI.references(in: event.content).lazy.compactMap { reference -> EventID? in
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
    let dimensions = attachment?.dimensions.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
    return HomeMedia(url: url, isVideo: isVideo, width: dimensions?.width, height: dimensions?.height)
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

/// The emoji runs the shared parser replaced, kept unchanged as the differential test's reference.
enum LegacyEmojiText {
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
