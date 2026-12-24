import Foundation
import NostrCrypto
import NostrKit

/// What lets this phone use one preview server for one account (docs/decisions/0010): a key of its own, made here, and
/// the grant, by which the account allowed that key once. The phone signs a pass with its key every day; no signer is
/// asked for that.
///
/// The key has a way out for the Keychain only, and none of it is printed, dumped or mirrored.
public struct MediaServerSignIn: Sendable {
  public let server: MediaServerAddress
  private let key: SecretKey
  /// Nil: the server is open, or whoever runs it lists this phone's key.
  public private(set) var grant: Event?

  /// This phone's key for the server, which whoever runs it may list instead of the account's.
  public var phone: PublicKey { key.publicKey }

  /// With a new key.
  public init(server: MediaServerAddress) { self.init(server: server, key: .random()) }

  package init(server: MediaServerAddress, key: SecretKey) { (self.server, self.key) = (server, key) }

  /// What the account signs, once, when the user taps "Sign in". `now` is the server's time (`MediaServerClock`).
  public func grantDraft(now: Int64) -> EventDraft { .mediaServerGrant(to: phone, server: server, now: now) }

  /// With the grant; nil unless it is this phone's, for this server, signed by `account`.
  public func with(grant: Event, of account: PublicKey) -> MediaServerSignIn? {
    guard grantDraft(now: grant.createdAt).isSigned(as: grant, by: account) else { return nil }
    var signIn = self
    signIn.grant = grant
    return signIn
  }

  /// This phone's key alone, which names no account.
  public var withoutGrant: MediaServerSignIn { MediaServerSignIn(server: server, key: key) }

  /// A pass for the next day; nil when it cannot be signed.
  public func pass(now: Int64) -> MediaServerPass? {
    (try? key.sign(.mediaServerPass(for: server, now: now))).map { MediaServerPass(event: $0, ends: now + .passLasts) }
  }

  /// Who asks. The pass goes in the header that is sent in full every time, the grant in one that HTTP/2 sends once.
  public func headers(_ pass: MediaServerPass) -> [String: String] {
    var headers = ["Authorization": "Nostr " + Self.encoded(pass.event)]
    if let grant { headers["Nostr-Grant"] = Self.encoded(grant) }
    return headers
  }

  /// URL-safe base64 without padding.
  private static func encoded(_ event: Event) -> String {
    Data(event.rawJSON).base64EncodedString()
      .replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
  }

  private struct Stored: Codable {
    let server: String
    let key: String
    let grant: String?
  }

  /// For the Keychain only, and in the package only: it holds the key.
  package var stored: Data {
    let stored = Stored(server: server.name, key: Hex.encode(key.bytes), grant: grant?.rawJSONString)
    guard let data = try? JSONEncoder().encode(stored) else { preconditionFailure("strings always encode") }
    return data
  }

  /// Nil when `stored` is none.
  package init?(stored data: Data) {
    guard let stored = try? JSONDecoder().decode(Stored.self, from: data),
      let server = MediaServerAddress(stored.server),
      let key = Hex.decode(stored.key).flatMap({ SecretKey(bytes: $0) })
    else { return nil }
    self.init(server: server, key: key)
    // Not compared with today's draft: one that an earlier version wrote otherwise still counts.
    grant = stored.grant.flatMap { try? Event(json: $0) }
  }
}

extension MediaServerSignIn: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "MediaServerSignIn(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// The phone's word to one server that it may be asked for a day (a token of Blossom's BUD-11). In memory only: a
/// launch signs a new one.
public struct MediaServerPass: Sendable, Equatable {
  let event: Event
  let ends: Int64

  /// Less than half a day is left: time for a new one.
  public func isDue(now: Int64) -> Bool { ends - now < .passLasts / 2 }

  public static func == (one: Self, other: Self) -> Bool { one.event.id == other.event.id }
}

extension MediaServerPass: CustomStringConvertible, CustomReflectable {
  public var description: String { "MediaServerPass(hidden)" }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

extension Int64 {
  /// The server takes no pass that lives longer than 25 hours.
  fileprivate static let passLasts: Int64 = 24 * 3_600
  /// Ten years, so that no renewal can fail.
  fileprivate static let grantLasts: Int64 = 3_650 * 24 * 3_600
  /// How far the server's clock may be behind.
  fileprivate static let slack: Int64 = 60
}

extension EventDraft {
  static let mediaServerKind = 24_242

  /// The account's word, once, that the key `phone` may use the server. It is no token for a Blossom server, which
  /// knows no `device`, and worthless without the phone's key.
  static func mediaServerGrant(to phone: PublicKey, server: MediaServerAddress, now: Int64) -> EventDraft {
    EventDraft(
      kind: mediaServerKind, content: "Let this phone load pictures and link previews through \(server.host)",
      tags: [
        ["t", "device"], ["server", server.host], ["device", phone.hex], ["expiration", String(now + .grantLasts)],
      ],
      createdAt: now)
  }

  static func mediaServerPass(for server: MediaServerAddress, now: Int64) -> EventDraft {
    EventDraft(
      kind: mediaServerKind, content: "Use \(server.host)",
      tags: [["t", "get"], ["server", server.host], ["expiration", String(now + .passLasts)]],
      createdAt: now - .slack)
  }
}

/// The server's time. It judges what is signed by its own clock, so a phone whose clock is wrong takes it from the
/// server's answers.
public struct MediaServerClock: Hashable, Sendable {
  private var ahead: Int64 = 0

  public init() {}

  /// `phone`: the phone's time, in Unix seconds.
  public func now(_ phone: Int64) -> Int64 { phone + ahead }

  /// Takes the time of an answer's `Date` header; one that is none changes nothing.
  public mutating func heard(date: String?, phone: Int64) {
    guard let date, let time = try? Date(date, strategy: .http) else { return }
    ahead = Int64(time.timeIntervalSince1970) - phone
  }
}
