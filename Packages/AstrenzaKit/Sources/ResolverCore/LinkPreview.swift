/// What a link card shows once its page was read (decision 0002, "Resolvers"): the Open Graph title, description and
/// image, and the image's size when the page states it. The card sizes to them (a declared height change, measured in
/// the batch that applies it).
public struct LinkPreview: Hashable, Sendable {
  /// `og:title`, else the page's `<title>`; whitespace collapsed, at most `maximumTitleLength` characters.
  public let title: String?
  /// `og:description`, else `<meta name="description">`; whitespace collapsed, at most `maximumDescriptionLength`
  /// characters.
  public let description: String?
  /// `og:image` as an absolute HTTPS URL of at most `maximumImageURLLength` bytes; any other form is left out (the
  /// loader would refuse it).
  public let image: String?
  /// `og:image:width` and `og:image:height` of `image`, when the page states both as whole numbers of pixels within
  /// `PictureSize.sides`; a page's numbers are untrusted, so anything else is left out.
  public let imageSize: PictureSize?
  /// `image` in a few characters, from the user's preview server: no page states it.
  public let imageBlurhash: Blurhash?
  /// When the page says it was published, in Unix seconds (`PageDate`). It adds to a card and makes none.
  public let published: Int64?

  public static let maximumTitleLength = 300
  public static let maximumDescriptionLength = 300
  /// A timeline keeps every preview it applied for its life, and a page may name an image URL as long as itself.
  public static let maximumImageURLLength = 2_048

  public init(
    title: String?, description: String? = nil, image: String?, imageSize: PictureSize? = nil,
    imageBlurhash: Blurhash? = nil, published: Int64? = nil
  ) {
    self.title = title.map { Self.cut($0, to: Self.maximumTitleLength) }
    self.description = description.map { Self.cut($0, to: Self.maximumDescriptionLength) }
    self.image = image
    self.imageSize = image == nil ? nil : imageSize
    self.imageBlurhash = image == nil ? nil : imageBlurhash
    self.published = published
  }

  public var isEmpty: Bool { title == nil && description == nil && image == nil }

  /// By scalars first, eight to a character: one letter holds any number of marks, and a card would lay out a page's
  /// whole megabyte of them.
  private static func cut(_ text: String, to limit: Int) -> String {
    String(Substring(text.unicodeScalars.prefix(limit * 8)).prefix(limit))
  }

  /// A picture's address somebody wrote beside a title: only an absolute HTTPS URL that is not too long.
  public static func pictureURL(_ url: String) -> String? { OpenGraph.absoluteHTTPS(url, pageURL: "") }

  /// A page as somebody else read it, such as the user's preview server: untrusted like the page, so its words are cut
  /// and cleaned and its picture's address is checked as `OpenGraph` does. Nil when nothing is left to show.
  public static func readElsewhere(
    title: String?, description: String?, image: String?, imageSize: PictureSize?, imageBlurhash: Blurhash?,
    published: String? = nil
  ) -> LinkPreview? {
    let preview = LinkPreview(
      title: title.flatMap(OpenGraph.clean), description: description.flatMap(OpenGraph.clean),
      image: image.flatMap(pictureURL), imageSize: imageSize,
      imageBlurhash: imageBlurhash, published: published.flatMap(PageDate.seconds))
    return preview.isEmpty ? nil : preview
  }
}

/// Reads the Open Graph tags of an HTML page (decision 0002, "Resolvers"): a byte scanner over the head, no script,
/// no DOM, no rendering. It stops at `</head>` or `<body>`, skips comments, scripts and styles, and reads `<meta>`
/// tags whose `property` or `name` is `og:title`, `og:description`, `description`, `og:image`, `og:image:secure_url`,
/// `og:image:url`, `og:image:width` or `og:image:height`, or says when it was published, and the `<title>` element.
/// Values are decoded as UTF-8 (`PageText` makes it of another encoding) with the common character references.
public enum OpenGraph {
  /// The preview of a page at `pageURL` (to resolve a root-relative or scheme-relative image); `nil` when the page
  /// names no title, description or usable image.
  public static func preview(html bytes: [UInt8], pageURL: String) -> LinkPreview? {
    var scanner = HTMLHeadScanner(bytes)
    var tags = OpenGraphTags()
    while let tag = scanner.nextTag() {
      switch tag {
      case .meta(let attributes):
        // Of the microdata only the date: what else it describes may be anything on the page.
        let item = attributes["itemprop"]?.lowercased()
        let key = (attributes["property"] ?? attributes["name"])?.lowercased() ?? (item == "datepublished" ? item : nil)
        guard let key, let content = attributes["content"] else { continue }
        tags.read(key, content)
      case .title(let text):
        if tags.title == nil { tags.title = text }
      }
    }
    let title = tags.ogTitle.flatMap(clean) ?? tags.title.flatMap(clean)
    let description = tags.ogDescription.flatMap(clean) ?? tags.description.flatMap(clean)
    let (image, size) = tags.image(pageURL: pageURL)
    let preview = LinkPreview(
      title: title, description: description, image: image, imageSize: size, published: tags.published)
    return preview.isEmpty ? nil : preview
  }

  /// On one line; nil when nothing is left. `LinkPreview` cuts it.
  static func clean(_ text: String) -> String? {
    let words = text.split(whereSeparator: { $0.isWhitespace })
    return words.isEmpty ? nil : words.joined(separator: " ")
  }

  /// `url` as an absolute HTTPS URL: as written, or scheme-relative (`//host/path`) or root-relative (`/path`) against
  /// the page's HTTPS origin; none past `LinkPreview.maximumImageURLLength` bytes.
  static func absoluteHTTPS(_ url: String, pageURL: String) -> String? {
    guard let absolute = absolute(url, pageURL: pageURL), absolute.utf8.count <= LinkPreview.maximumImageURLLength
    else { return nil }
    return absolute
  }

  private static func absolute(_ url: String, pageURL: String) -> String? {
    guard !url.isEmpty, !url.contains(where: { $0.isWhitespace }) else { return nil }
    if url.lowercased().hasPrefix("https://") { return url }
    guard pageURL.lowercased().hasPrefix("https://") else { return nil }
    if url.hasPrefix("//") { return "https:" + url }
    guard url.hasPrefix("/") else { return nil }
    let rest = pageURL.dropFirst("https://".count)
    let host = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
    guard !host.isEmpty else { return nil }
    return "https://" + host + url
  }
}

/// The tags of a head a preview reads, as they come.
struct OpenGraphTags {
  /// One `og:image` and the tags that follow it up to the next: its other URLs and its stated size.
  struct Image {
    var urls: [String] = []
    var width: String?
    var height: String?
  }

  var ogTitle: String?
  var title: String?
  var ogDescription: String?
  var description: String?
  var images: [Image] = []
  var published: Int64?

  /// A `<meta>` tag whose `property` or `name` is `key`; the first of each kind counts, and an image's size belongs to
  /// the `og:image` before it.
  mutating func read(_ key: String, _ content: String) {
    switch key {
    case "og:title": ogTitle = ogTitle ?? content
    case "og:description": ogDescription = ogDescription ?? content
    case "description": description = description ?? content
    case "og:image": images.append(Image(urls: [content]))
    case "og:image:secure_url", "og:image:url":
      if images.isEmpty { images.append(Image()) }
      images[images.count - 1].urls.append(content)
    case "og:image:width", "og:image:height": readSide(key, content)
    case "article:published_time", "og:article:published_time", "og:published_time", "datepublished", "pubdate":
      published = published ?? PageDate.seconds(content)
    default: break
    }
  }

  /// A side of the last image's size: none before the first image.
  private mutating func readSide(_ key: String, _ content: String) {
    guard var image = images.last else { return }
    if key == "og:image:width" { image.width = image.width ?? content } else { image.height = image.height ?? content }
    images[images.count - 1] = image
  }

  /// The first image with a usable URL (`OpenGraph.absoluteHTTPS`), and its size when it states both sides sanely.
  func image(pageURL: String) -> (String?, PictureSize?) {
    for image in images {
      let urls = image.urls.lazy.compactMap { OpenGraph.absoluteHTTPS($0.trimmingASCIIWhitespace(), pageURL: pageURL) }
      guard let url = urls.first else { continue }
      guard let width = image.width.flatMap(PictureSize.side), let height = image.height.flatMap(PictureSize.side)
      else { return (url, nil) }
      return (url, PictureSize(width: width, height: height))
    }
    return (nil, nil)
  }
}

/// The tags of an HTML head that a preview reads.
enum HTMLHeadTag: Equatable {
  /// A `<meta>` tag's attributes, names lower-cased, values decoded.
  case meta([String: String])
  /// The text of a `<title>` element, decoded.
  case title(String)
}

/// Walks the tags of an HTML document's head in order. Ends at `</head>`, `<body>` or the end of the bytes.
struct HTMLHeadScanner {
  private let bytes: [UInt8]
  private var index = 0
  private var ended = false

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  mutating func nextTag() -> HTMLHeadTag? {
    while !ended, let open = find(UInt8(ascii: "<"), from: index) {
      index = open + 1
      if starts(with: "!--", at: index) {
        index = find("-->", from: index + 3).map { $0 + 3 } ?? bytes.count
        continue
      }
      let name = tagName(at: index)
      // A tag or element the bytes cut short (a capped load) is left out, and so is everything after it: it runs to the
      // end of the bytes, so nothing after it can end either. Scanning on from the next `<` instead would scan to the
      // end again for each such tag, which a page of unterminated tags turns into minutes.
      switch name {
      case "meta":
        guard let (attributes, end) = self.attributes(from: index + name.utf8.count) else {
          ended = true
          break
        }
        index = end
        return .meta(attributes)
      case "title":
        guard let (_, start) = attributes(from: index + name.utf8.count),
          let end = findIgnoringCase("</title", from: start)
        else {
          ended = true
          break
        }
        index = end
        return .title(HTMLText.decode(bytes[start..<end]))
      case "script", "style":
        // Nothing after a script or style that does not end is read: it may hold markup-like text.
        guard let (_, start) = attributes(from: index + name.utf8.count),
          let end = findIgnoringCase("</" + name, from: start)
        else {
          ended = true
          break
        }
        index = end
      case "/head", "body":
        ended = true
      default:
        break
      }
    }
    ended = true
    return nil
  }

  /// The tag name at `start`, lower-cased (with a leading `/` for an end tag).
  private func tagName(at start: Int) -> String {
    var end = start
    if end < bytes.count, bytes[end] == UInt8(ascii: "/") { end += 1 }
    while end < bytes.count, Self.isNameByte(bytes[end]) { end += 1 }
    return HTMLText.utf8(bytes[start..<end]).lowercased()
  }

  /// The attributes from `start` to the tag's `>`, and the index after it; `nil` when the tag does not end.
  private func attributes(from start: Int) -> ([String: String], Int)? {
    var attributes: [String: String] = [:]
    var position = start
    while position < bytes.count {
      let byte = bytes[position]
      if byte == UInt8(ascii: ">") { return (attributes, position + 1) }
      guard Self.isNameByte(byte) else {
        position += 1
        continue
      }
      let nameStart = position
      while position < bytes.count, Self.isNameByte(bytes[position]) { position += 1 }
      let name = HTMLText.utf8(bytes[nameStart..<position]).lowercased()
      position = skipSpaces(position)
      guard position < bytes.count, bytes[position] == UInt8(ascii: "=") else {
        if attributes[name] == nil { attributes[name] = "" }
        continue
      }
      guard let (value, end) = attributeValue(at: skipSpaces(position + 1)) else { return nil }
      position = end
      if attributes[name] == nil { attributes[name] = HTMLText.decode(value) }
    }
    return nil
  }

  /// A quoted or bare attribute value at `start`, and the index after it; `nil` when a quote does not end.
  private func attributeValue(at start: Int) -> (ArraySlice<UInt8>, Int)? {
    guard start < bytes.count else { return nil }
    let quote = bytes[start]
    if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
      guard let end = find(quote, from: start + 1) else { return nil }
      return (bytes[(start + 1)..<end], end + 1)
    }
    var end = start
    while end < bytes.count, !Self.isSpace(bytes[end]), bytes[end] != UInt8(ascii: ">") { end += 1 }
    return (bytes[start..<end], end)
  }

  private func skipSpaces(_ start: Int) -> Int {
    var position = start
    while position < bytes.count, Self.isSpace(bytes[position]) { position += 1 }
    return position
  }

  private func find(_ byte: UInt8, from start: Int) -> Int? {
    guard start < bytes.count else { return nil }
    return bytes[start...].firstIndex(of: byte)
  }

  private func find(_ text: String, from start: Int) -> Int? {
    let needle = Array(text.utf8)
    var position = start
    while position + needle.count <= bytes.count {
      if bytes[position..<(position + needle.count)].elementsEqual(needle) { return position }
      position += 1
    }
    return nil
  }

  private func findIgnoringCase(_ text: String, from start: Int) -> Int? {
    let needle = Array(text.utf8)
    var position = start
    while position + needle.count <= bytes.count {
      if zip(bytes[position..<(position + needle.count)], needle).allSatisfy({ Self.lowered($0) == $1 }) {
        return position
      }
      position += 1
    }
    return nil
  }

  private func starts(with text: String, at start: Int) -> Bool {
    let needle = Array(text.utf8)
    return start + needle.count <= bytes.count && bytes[start..<(start + needle.count)].elementsEqual(needle)
  }

  private static func lowered(_ byte: UInt8) -> UInt8 {
    (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
  }

  private static func isSpace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
  }

  private static func isNameByte(_ byte: UInt8) -> Bool {
    !isSpace(byte) && byte != UInt8(ascii: ">") && byte != UInt8(ascii: "=") && byte != UInt8(ascii: "/")
      && byte != UInt8(ascii: "\"") && byte != UInt8(ascii: "'") && byte != UInt8(ascii: "<")
  }
}

/// Text of an HTML attribute or element: UTF-8 (invalid bytes replaced), with numeric character references and the
/// common named ones decoded.
enum HTMLText {
  static let named: [String: String] = [
    "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "ndash": "–", "mdash": "—",
    "hellip": "…", "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
  ]

  /// The bytes as UTF-8, each invalid byte replaced by U+FFFD (a page's bytes are untrusted; nothing traps).
  static func utf8(_ bytes: ArraySlice<UInt8>) -> String {
    var scalars = String.UnicodeScalarView()
    var decoder = UTF8()
    var iterator = bytes.makeIterator()
    while true {
      switch decoder.decode(&iterator) {
      case .scalarValue(let scalar): scalars.append(scalar)
      case .error: scalars.append("\u{FFFD}")
      case .emptyInput: return String(scalars)
      }
    }
  }

  static func decode(_ bytes: ArraySlice<UInt8>) -> String {
    let text = utf8(bytes)
    guard text.contains("&") else { return text }
    var result = ""
    var rest = text[...]
    while let amp = rest.firstIndex(of: "&") {
      result += rest[..<amp]
      let after = rest[rest.index(after: amp)...]
      if let semicolon = after.prefix(12).firstIndex(of: ";"), let decoded = reference(after[..<semicolon]) {
        result += decoded
        rest = after[after.index(after: semicolon)...]
      } else {
        result += "&"
        rest = after
      }
    }
    return result + rest
  }

  private static func reference(_ name: Substring) -> String? {
    if name.hasPrefix("#x") || name.hasPrefix("#X") {
      return UInt32(name.dropFirst(2), radix: 16).flatMap(scalar)
    }
    if name.hasPrefix("#") { return UInt32(name.dropFirst(), radix: 10).flatMap(scalar) }
    return named[String(name)]
  }

  private static func scalar(_ value: UInt32) -> String? {
    guard value != 0, let scalar = Unicode.Scalar(value) else { return nil }
    return String(Character(scalar))
  }
}
