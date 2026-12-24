import AstrenzaCore
import Foundation
import NostrKit
import ResolverCore

/// Why the server does not take this phone: only the user can change that, or whoever runs the server.
public enum MediaServerRefusal: Hashable, Sendable {
  /// The grant ended, or the server takes none from before some day: the account signs in again.
  case signIn
  /// The server knows itself by another name than the address that was typed.
  case name
  /// Whoever runs the server did not allow the account or this phone.
  case notAllowed
}

/// What an answer means, by its status and the word the server puts beside it (`X-Reason`).
public enum MediaServerReply: Hashable, Sendable {
  case fine
  /// The request itself is wrong: it would be again.
  case wrongRequest
  /// The pass ended or was made by a wrong clock: a new one, with the server's time.
  case passEnded
  case refused(MediaServerRefusal)
  /// The picture's own host failed, or this is no usable picture. The server is well.
  case noPicture
  /// Too much for a minute or a day, and how long that lasts.
  case limited(Interval)
  /// The server is in trouble, or something else answers in its place.
  case trouble(Trouble)

  public enum Trouble: Hashable, Sendable {
    case busy
    /// Whoever runs it has not finished setting it up.
    case notSetUp
    case other
  }

  static let reasonHeader = "X-Reason"
  /// The headers of an answer that are read.
  public static let headers = [
    reasonHeader, "Date", "Retry-After", MediaServerCopy.sizeHeader, MediaServerCopy.bytesHeader,
    MediaServerCopy.blurhashHeader,
  ]

  /// `headers`: by their names in lower case.
  public init(status: Int, headers: [String: String]) {
    let reason = headers[Self.reasonHeader.lowercased()]
    self =
      switch status {
      case 200: .fine
      case 422: .noPicture
      case 429: .limited(Self.wait(headers["retry-after"]))
      default: reason.flatMap { Self.words[Word(status, $0)] } ?? .trouble(.other)
      }
  }

  private struct Word: Hashable {
    let status: Int
    let reason: String

    init(_ status: Int, _ reason: String) { (self.status, self.reason) = (status, reason) }
  }

  /// What counts only with the server's word: without it, the answer is somebody else's, such as of a proxy in front.
  private static let words: [Word: MediaServerReply] = [
    Word(400, "bad_request"): .wrongRequest, Word(404, "not_found"): .wrongRequest,
    Word(401, "pass"): .passEnded, Word(401, "sign_in"): .refused(.signIn), Word(401, "name"): .refused(.name),
    Word(403, "not_allowed"): .refused(.notAllowed),
    Word(503, "busy"): .trouble(.busy), Word(503, "not_set_up"): .trouble(.notSetUp),
  ]

  /// Between a minute and an hour, whatever the server says.
  private static func wait(_ text: String?) -> Interval {
    .seconds(min(max(text.flatMap { Int64($0) } ?? 60, 60), 3_600))
  }
}

/// A picture as the server hands it over: a small copy, and what the original is.
public struct MediaServerCopy: Hashable, Sendable {
  public let bytes: Data
  /// The original's size in pixels, turned upright. Whatever the app keeps or lays out is this size: a box computed
  /// from the copy would round to another shape.
  public let width: Int
  public let height: Int
  /// How many bytes the original has, when the server says so.
  public let originalBytes: Int?
  /// For the next time, when the picture may have gone from the device.
  public let blurhash: Blurhash?

  static let sizeHeader = "Picture-Size"
  static let bytesHeader = "Picture-Bytes"
  static let blurhashHeader = "Picture-Blurhash"

  /// Nil when the server did not say how large the original is.
  public init?(bytes: Data, headers: [String: String]) {
    let sides = (headers[Self.sizeHeader.lowercased()] ?? "").split(separator: "x", omittingEmptySubsequences: false)
      .map { $0.utf8.count <= 9 ? Int($0) ?? 0 : 0 }
    guard sides.count == 2, sides.allSatisfy({ $0 > 0 }) else { return nil }
    self.bytes = bytes
    (width, height) = (sides[0], sides[1])
    originalBytes = headers[Self.bytesHeader.lowercased()].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    blurhash = headers[Self.blurhashHeader.lowercased()].flatMap(Blurhash.init)
  }
}

/// What the server says of itself and of who asks (`GET /v1/status`).
public struct MediaServerStatus: Hashable, Sendable {
  /// Whom it knows: the account that signed in, or without a sign-in this phone.
  public let person: PublicKey
  public let isAllowed: Bool
  /// The end of the permission in Unix seconds, for people who have one: the first second after their last day (UTC).
  public let until: Int64?
  public let version: String?
  /// It says how much it sent (`MediaServerUsage`).
  public let tellsUsage: Bool

  private struct Answer: Decodable {
    let person: String
    let allowed: Bool
    let until: String?
    let version: String?
    let can: [String]?
  }

  /// Nil when the answer is not a picture server's.
  public init?(_ body: Data) {
    guard let answer = try? JSONDecoder().decode(Answer.self, from: body), let person = PublicKey(hex: answer.person),
      answer.can?.contains("picture") ?? true
    else { return nil }
    self.person = person
    isAllowed = answer.allowed
    until = answer.until.flatMap { try? Date.ISO8601FormatStyle().parse($0) }.map { Int64($0.timeIntervalSince1970) }
    // Shown as it is, so nothing long.
    version = answer.version.map { String($0.prefix(40)) }
    tellsUsage = answer.can?.contains("usage") ?? false
  }
}
