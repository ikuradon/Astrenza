import NostrKit

/// One left-to-right pass over the content (decision 0002, "Content parser"). It walks characters, so every range
/// falls on a character boundary, and each position is looked at a bounded number of times: a run that fails as a
/// token is skipped whole, never scanned again from each of its characters.
struct ContentScanner {
  static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic"]
  static let videoExtensions: Set<String> = ["mp4", "mov", "webm", "m4v", "m3u8"]

  private enum Match {
    case token(Range<String.Index>, ContentPart.Kind)
    /// Not a token: the characters up to here stay text and are not looked at again.
    case skip(to: String.Index)
  }

  let text: String
  let context: ContentContext
  let limits: ContentLimits
  private(set) var parts: [ContentPart] = []
  private(set) var isComplete = true
  private var attachments: [[UInt8]: MediaAttachment] = [:]
  private let hints: ReferenceHints
  private var seenMedia = Set<[UInt8]>()
  private var hasCard = false
  private var tokens = 0
  private var drawn = 0
  private var distinct = Set<String>()
  /// Where the parsed region ends, and whether that is the end of the text.
  private var end: String.Index
  private var isWholeText: Bool

  init(text: String, context: ContentContext, limits: ContentLimits) {
    self.text = text
    self.context = context
    self.limits = limits
    end = Self.parseEnd(of: text, bytes: limits.contentBytes)
    isWholeText = end == text.endIndex
    hints = ReferenceHints(context)
    for attachment in context.attachments where attachments[Array(attachment.url.utf8)] == nil {
      attachments[Array(attachment.url.utf8)] = attachment
    }
  }

  /// The end of the last character that fits in `bytes`.
  static func parseEnd(of text: String, bytes: Int) -> String.Index {
    guard text.utf8.count > bytes else { return text.endIndex }
    var used = 0
    var index = text.startIndex
    while index < text.endIndex {
      let size = text[index].utf8.count
      guard used + size <= bytes else { break }
      used += size
      index = text.index(after: index)
    }
    return index
  }

  mutating func scan() {
    isComplete = isWholeText
    var pending = text.startIndex
    var index = text.startIndex
    var previous: Character?
    while index < end {
      guard tokens < limits.tokens else {
        isComplete = false
        break
      }
      let character = text[index]
      switch match(at: index, character, after: previous) {
      case .token(let range, let kind)?:
        appendText(pending..<range.lowerBound)
        parts.append(ContentPart(range: range, kind: kind))
        tokens += 1
        previous = text[text.index(before: range.upperBound)]
        index = range.upperBound
        pending = index
      case .skip(let upper)?:
        previous = text[text.index(before: upper)]
        index = upper
      case nil:
        previous = character
        index = text.index(after: index)
      }
    }
    appendText(pending..<text.endIndex)
  }

  /// The attachments whose URL no media part of the text holds, each URL once, web URLs only.
  mutating func unseenAttachments(_ list: [MediaAttachment]) -> [WebLink] {
    list.compactMap { attachment in
      let key = Array(attachment.url.utf8)
      guard Self.isWebURL(attachment.url, limits: limits), seenMedia.insert(key).inserted else { return nil }
      return WebLink(
        url: attachment.url, kind: Self.isVideo(attachment.url, attachment) ? .video : .image,
        attachment: attachment, isRepeat: false, isCard: false)
    }
  }

  private mutating func appendText(_ range: Range<String.Index>) {
    guard !range.isEmpty else { return }
    parts.append(ContentPart(range: range, kind: .text))
  }

  private mutating func match(at index: String.Index, _ character: Character, after previous: Character?) -> Match? {
    switch character.singleByte {
    case UInt8(ascii: "h"), UInt8(ascii: "H"): webURL(at: index, after: previous)
    case UInt8(ascii: "n"), UInt8(ascii: "N"): reference(at: index)
    case UInt8(ascii: "#"): hashtag(at: index, after: previous)
    case UInt8(ascii: ":"): emoji(at: index)
    default: character == "＃" ? hashtag(at: index, after: previous) : nil
    }
  }

  // MARK: Web URLs

  /// `http://` or `https://` (any case) after a character that cannot be part of a scheme, an authority that starts
  /// with a letter, a digit or `[`, then ASCII URL characters; trailing punctuation and unbalanced closing brackets
  /// are left out.
  private mutating func webURL(at index: String.Index, after previous: Character?) -> Match? {
    if let byte = previous?.singleByte, byte.isASCIIAlphanumeric || "+-.".utf8.contains(byte) { return nil }
    guard let afterScheme = matchASCII("https://", at: index) ?? matchASCII("http://", at: index) else { return nil }
    var runEnd = afterScheme
    while runEnd < end, let byte = text[runEnd].singleByte, Self.isURLByte(byte) { runEnd = text.index(after: runEnd) }
    guard runEnd > afterScheme, let first = text[afterScheme].singleByte,
      first.isASCIIAlphanumeric || first == UInt8(ascii: "[")
    else { return nil }
    // A run cut by the parsed region's end may go on past it: its real end is unknown.
    if runEnd == end && !isWholeText { return .skip(to: runEnd) }
    if text.utf8.distance(from: index, to: runEnd) > limits.urlBytes { return .skip(to: runEnd) }
    let urlEnd = trimmedURLEnd(from: index, to: runEnd)
    return .token(index..<urlEnd, .url(classify(String(text[index..<urlEnd]))))
  }

  private func trimmedURLEnd(from start: String.Index, to runEnd: String.Index) -> String.Index {
    let bytes = text.utf8[start..<runEnd]
    var parentheses = bytes.reduce(0) { $0 + ($1 == UInt8(ascii: "(") ? 1 : $1 == UInt8(ascii: ")") ? -1 : 0) }
    var brackets = bytes.reduce(0) { $0 + ($1 == UInt8(ascii: "[") ? 1 : $1 == UInt8(ascii: "]") ? -1 : 0) }
    var end = runEnd
    while end > start {
      let last = text.index(before: end)
      let byte = text[last].singleByte ?? 0
      if ".,:;!?'*".utf8.contains(byte) {
        end = last
      } else if byte == UInt8(ascii: ")") && parentheses < 0 {
        parentheses += 1
        end = last
      } else if byte == UInt8(ascii: "]") && brackets < 0 {
        brackets += 1
        end = last
      } else {
        break
      }
    }
    return end
  }

  private mutating func classify(_ url: String) -> WebLink {
    let key = Array(url.utf8)
    let attachment = attachments[key]
    let pathExtension = Self.pathExtension(url)
    let isMedia =
      attachment != nil || Self.imageExtensions.contains(pathExtension) || Self.videoExtensions.contains(pathExtension)
    guard isMedia else {
      defer { hasCard = true }
      return WebLink(url: url, kind: .link, attachment: nil, isRepeat: false, isCard: !hasCard)
    }
    return WebLink(
      url: url, kind: Self.isVideo(url, attachment) ? .video : .image, attachment: attachment,
      isRepeat: !seenMedia.insert(key).inserted, isCard: false)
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

  /// An `imeta` URL that may get a box: an `http` or `https` scheme (any case), an authority, within the URL cap.
  static func isWebURL(_ url: String, limits: ContentLimits) -> Bool {
    guard url.utf8.count <= limits.urlBytes else { return false }
    let bytes = Array(url.utf8.prefix(9)).map { $0.asciiLowercased }
    for scheme in ["https://", "http://"] {
      let schemeBytes = Array(scheme.utf8)
      if bytes.starts(with: schemeBytes), bytes.count > schemeBytes.count { return true }
    }
    return false
  }

  /// RFC 3986 unreserved, reserved and `%`.
  static func isURLByte(_ byte: UInt8) -> Bool {
    byte.isASCIIAlphanumeric || "-._~:/?#[]@!$&'()*+,;=%".utf8.contains(byte)
  }

  // MARK: nostr: references

  /// One or more `nostr:` schemes (any case; a doubled scheme is a common paste mistake) and a NIP-19 entity. An
  /// `nsec` is never decoded. A failed reference skips to its last scheme's colon, where a shortcode may still start.
  private mutating func reference(at index: String.Index) -> Match? {
    var cursor = index
    var lastColon: String.Index?
    while let afterScheme = matchASCII("nostr:", at: cursor) {
      lastColon = text.index(before: afterScheme)
      cursor = afterScheme
    }
    guard let lastColon else { return nil }
    var runEnd = cursor
    while runEnd < end, let byte = text[runEnd].singleByte, byte.isASCIIAlphanumeric {
      runEnd = text.index(after: runEnd)
    }
    let entity = text[cursor..<runEnd]
    guard !entity.isEmpty, !(runEnd == end && !isWholeText), !Self.isPrivateKeyPrefix(entity),
      text.utf8.distance(from: index, to: runEnd) <= limits.referenceBytes,
      let decoded = try? NIP19Entity(bech32: String(entity))
    else { return .skip(to: lastColon) }
    return .token(
      index..<runEnd,
      .reference(NostrReference(entity: decoded, relays: hints.relays(for: decoded), isQuoteCard: false)))
  }

  /// `nsec1` in any case: the text is never handed to the decoder.
  static func isPrivateKeyPrefix(_ entity: Substring) -> Bool {
    Array(entity.utf8.prefix(5)).map(\.asciiLowercased) == Array("nsec1".utf8)
  }

  // MARK: Hashtags

  /// `#` or `＃` after the start, a space or a character that is no letter, mark, digit, `_`, `&`, `/` or `#`; then
  /// letters, marks, digits and `_` of any script, at least one of them neither a digit nor `_`.
  private func hashtag(at index: String.Index, after previous: Character?) -> Match? {
    if let previous, Self.isHashtagCharacter(previous) || "&/#＃".contains(previous) { return nil }
    let start = text.index(after: index)
    var cursor = start
    var hasLetter = false
    while cursor < end, Self.isHashtagCharacter(text[cursor]) {
      if !Self.isDigitOrUnderscore(text[cursor]) { hasLetter = true }
      cursor = text.index(after: cursor)
    }
    guard cursor > start, hasLetter else { return nil }
    if cursor == end && !isWholeText { return .skip(to: cursor) }
    guard text.utf8.distance(from: index, to: cursor) <= limits.hashtagBytes else { return .skip(to: cursor) }
    return .token(index..<cursor, .hashtag(Hashtag(name: String(text[start..<cursor]))))
  }

  static func isHashtagCharacter(_ character: Character) -> Bool {
    if character == "_" { return true }
    guard let scalar = character.unicodeScalars.first else { return false }
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
      .spacingMark, .enclosingMark, .decimalNumber:
      return true
    default:
      return false
    }
  }

  private static func isDigitOrUnderscore(_ character: Character) -> Bool {
    character == "_" || character.unicodeScalars.first?.properties.generalCategory == .decimalNumber
  }

  // MARK: Custom emoji

  /// `:shortcode:` whose shortcode the event's `emoji` tags name, the first `emojiDrawn` of the first
  /// `emojiDistinct` shortcodes. Anything else leaves the colon as text, and the next colon may start one.
  private mutating func emoji(at index: String.Index) -> Match? {
    guard !context.emoji.isEmpty, drawn < limits.emojiDrawn else { return nil }
    let start = text.index(after: index)
    var close = start
    while close < end, let byte = text[close].singleByte, Self.isShortcodeByte(byte) {
      close = text.index(after: close)
    }
    guard close > start, close < end, text[close] == ":" else { return nil }
    let shortcode = String(text[start..<close])
    guard let url = context.emoji[shortcode], distinct.contains(shortcode) || distinct.count < limits.emojiDistinct
    else { return nil }
    distinct.insert(shortcode)
    drawn += 1
    return .token(index..<text.index(after: close), .emoji(shortcode: shortcode, url: url))
  }

  /// NIP-30: letters, digits, `-` and `_` (`CustomEmoji.isValidShortcode`).
  static func isShortcodeByte(_ byte: UInt8) -> Bool {
    byte.isASCIIAlphanumeric || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
  }

  // MARK: Characters

  /// The index after `lowercase` (ASCII) at `index`, matched in any case, within the parsed region.
  private func matchASCII(_ lowercase: String, at index: String.Index) -> String.Index? {
    var cursor = index
    for expected in lowercase.utf8 {
      guard cursor < end, let byte = text[cursor].singleByte, byte.asciiLowercased == expected else { return nil }
      cursor = text.index(after: cursor)
    }
    return cursor
  }
}

extension Character {
  /// The byte of a one-byte (ASCII) character; nil for any other, `\r\n` included.
  var singleByte: UInt8? {
    let utf8 = utf8
    return utf8.count == 1 ? utf8.first : nil
  }
}

extension UInt8 {
  var isASCIIAlphanumeric: Bool {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(self) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(self)
      || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(self)
  }

  var asciiLowercased: UInt8 { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(self) ? self + 32 : self }
}
