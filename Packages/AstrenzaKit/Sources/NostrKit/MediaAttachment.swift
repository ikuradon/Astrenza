/// NIP-92 inline media metadata from an `imeta` tag: space-delimited `key value` entries, `url` required.
///
/// Unknown keys are kept in `fields`; a known key with an unreadable value (a malformed `dim`) is left nil rather
/// than dropping the attachment, since the URL is still usable.
public struct MediaAttachment: Hashable, Sendable {
  public struct Dimensions: Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
      self.width = width
      self.height = height
    }

    /// Parses `<width>x<height>` with both positive.
    public init?(_ string: String) {
      let parts = string.split(separator: "x", omittingEmptySubsequences: false)
      guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else {
        return nil
      }
      self.init(width: width, height: height)
    }
  }

  public struct Field: Hashable, Sendable {
    public var key: String
    public var value: String
  }

  public var url: String
  /// `m`: the MIME type.
  public var mimeType: String?
  /// `dim`: pixel size, the basis for reserving a media box before the image loads.
  public var dimensions: Dimensions?
  public var blurhash: String?
  public var alt: String?
  /// `x`: lowercase hex SHA-256 of the file, when valid.
  public var sha256: String?
  /// `fallback` URLs, in order.
  public var fallbacks: [String]
  /// Every entry in order, known and unknown.
  public var fields: [Field]

  /// Nil unless the tag is `imeta` with a non-empty `url` entry.
  public init?(tag: Tag) {
    guard tag.name == "imeta" else { return nil }
    let fields = tag.fields.dropFirst().compactMap { entry -> Field? in
      // Scalars, not characters: a value starting with a combining mark would join the space into one character.
      let scalars = entry.unicodeScalars
      guard let space = scalars.firstIndex(of: " ") else { return nil }
      return Field(key: String(scalars[..<space]), value: String(scalars[scalars.index(after: space)...]))
    }
    func first(_ key: String) -> String? { fields.first { $0.key == key }?.value }
    guard let url = first("url"), !url.isEmpty else { return nil }
    self.url = url
    self.fields = fields
    mimeType = first("m")
    dimensions = first("dim").flatMap(Dimensions.init)
    blurhash = first("blurhash")
    alt = first("alt")
    sha256 = first("x").flatMap { Hex.isLowercase($0, byteCount: 32) ? $0 : nil }
    fallbacks = fields.filter { $0.key == "fallback" }.map(\.value)
  }
}

extension Event {
  /// The NIP-92 media attachments of this event; tags without a `url` are skipped.
  public var mediaAttachments: [MediaAttachment] { tags.compactMap(MediaAttachment.init(tag:)) }

  /// The first attachment whose `url` equals `url` exactly.
  public func mediaAttachment(for url: String) -> MediaAttachment? {
    mediaAttachments.first { $0.url.utf8.elementsEqual(url.utf8) }
  }
}
