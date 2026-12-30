import AstrenzaCore
import Foundation

/// How a connection ended, or an attempt at one, in the words of whoever ended it.
public struct ConnectionEnd: Hashable, Sendable {
  /// The WebSocket close code, when the relay sent one.
  public var code: Int?
  /// The HTTP status with which the relay answered the upgrade instead of opening.
  public var status: Int?
  /// What that answer said about trying again.
  public var retryAfter: Interval?

  public init(code: Int? = nil, status: Int? = nil, retryAfter: Interval? = nil) {
    self.code = code
    self.status = status
    self.retryAfter = retryAfter
  }

  /// The relay said something, so it was reached. 1006 is no code of its own: it stands for an end without one.
  public var isFromRelay: Bool { status != nil || (code != nil && code != Self.noCloseFrame) }

  /// The relay wants fewer connections of this device: too many requests, a rule of its own, or "try again later".
  public var isRefusal: Bool { status == 429 || code == 1008 || code == 1013 }

  /// The relay is there and cannot serve anybody at the moment.
  public var isBusy: Bool { status == 503 }

  private static let noCloseFrame = 1006

  /// The header `Retry-After`: seconds, or a date. Nil when it is neither. A stranger wrote it: a number too large for
  /// any type is a long time, and what is over is no time.
  public static func retryAfter(_ text: String, unixTime: Int64) -> Interval? {
    let text = text.trimmingCharacters(in: .whitespaces)
    if !text.isEmpty, text.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
      return .seconds(min(Int64(text) ?? longest, longest))
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    guard let date = formatter.date(from: text) else { return nil }
    let seconds = date.timeIntervalSince1970 - Double(unixTime)
    return .seconds(Int64(min(max(seconds, 0), Double(longest))))
  }

  /// A day in seconds: nothing waits so long, and it fits every type.
  private static let longest: Int64 = 86_400
}

/// Why nobody connects to a relay now, and until when.
public struct ConnectionHold: Hashable, Sendable {
  public enum Reason: Hashable, Sendable {
    /// The app connected to it too often lately (`ConnectionLedger`).
    case floor
    /// The relay said that it wants fewer connections (`ConnectionEnd.isRefusal`).
    case refused
    /// The relay said that it cannot serve anybody at the moment (`ConnectionEnd.isBusy`).
    case busy
  }

  public var until: Instant
  public var reason: Reason

  public init(until: Instant, reason: Reason) {
    self.until = until
    self.reason = reason
  }
}
