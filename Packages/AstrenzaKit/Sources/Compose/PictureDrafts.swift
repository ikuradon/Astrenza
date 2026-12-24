import NostrCrypto
import NostrKit

/// A picture of a post that is on a server by now: its address stands in the text, the rest goes into the post's `imeta`
/// tag (NIP-92).
public struct UploadedPicture: Hashable, Sendable {
  public let url: String
  public let mediaType: String
  /// Of the file, in lowercase hex.
  public let sha256: String
  public let width: Int
  public let height: Int
  /// The picture blurred, in a few characters, for boxes that wait for it; nil: a draft from before the app made one.
  public let blurhash: String?
  /// What it shows, for people who cannot see it; empty: nobody said.
  public let alt: String

  public init(
    url: String, mediaType: String, sha256: String, width: Int, height: Int, blurhash: String? = nil, alt: String
  ) {
    self.url = url
    self.mediaType = mediaType
    self.sha256 = sha256
    self.width = width
    self.height = height
    self.blurhash = blurhash
    self.alt = alt
  }

  var attachment: MediaAttachment? {
    var fields = ["imeta", "url \(url)", "m \(mediaType)", "x \(sha256)", "dim \(width)x\(height)"]
    if let blurhash { fields.append("blurhash \(blurhash)") }
    if !alt.allSatisfy(\.isWhitespace) { fields.append("alt \(alt)") }
    return MediaAttachment(tag: Tag(fields))
  }
}

extension EventDraft {
  /// The text with the pictures' addresses under it, each on a line of its own.
  static func content(_ text: String, _ pictures: [UploadedPicture]) -> String {
    guard !pictures.isEmpty else { return text }
    return ((text.allSatisfy(\.isWhitespace) ? [] : [text]) + pictures.map(\.url)).joined(separator: "\n")
  }

  /// How long an upload may take to begin, in seconds, and how far a server's clock may be behind.
  private static let authorizedFor: Int64 = 300
  private static let clockSlack: Int64 = 60

  /// The account's word to one server that it may store one file (Blossom, BUD-11, kind 24242): the file with this
  /// SHA-256, on the server named `host`, for the next minutes. It goes to that server with the file and to no relay.
  public static func uploadAuthorization(sha256: String, host: String, now: Int64) -> EventDraft {
    let tags: [Tag] = [
      ["t", "upload"], ["x", sha256], ["expiration", String(now + authorizedFor)], ["server", host.lowercased()],
    ]
    // A server refuses one that is dated ahead of its own clock.
    return EventDraft(kind: 24_242, content: "Upload a picture", tags: tags, createdAt: now - clockSlack)
  }
}
