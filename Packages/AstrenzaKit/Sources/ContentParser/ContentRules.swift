import NostrKit

/// The character rules the scanner applies (decision 0002, "Content parser").
extension ContentScanner {
  static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic"]
  static let videoExtensions: Set<String> = ["mp4", "mov", "webm", "m4v", "m3u8"]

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

  /// The NIP-19 prefixes of the entities a `nostr:` URI may reference.
  static let referencePrefixes = ["npub1", "nprofile1", "note1", "nevent1", "naddr1"]

  /// `nsec1` in any case: the text is never handed to the decoder.
  static func isPrivateKeyPrefix(_ entity: Substring) -> Bool {
    Array(entity.utf8.prefix(5)).map(\.asciiLowercased) == Array("nsec1".utf8)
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

  static func isDigitOrUnderscore(_ character: Character) -> Bool {
    character == "_" || character.unicodeScalars.first?.properties.generalCategory == .decimalNumber
  }

  /// NIP-30: letters, digits, `-` and `_` (`CustomEmoji.isValidShortcode`).
  static func isShortcodeByte(_ byte: UInt8) -> Bool {
    byte.isASCIIAlphanumeric || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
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
