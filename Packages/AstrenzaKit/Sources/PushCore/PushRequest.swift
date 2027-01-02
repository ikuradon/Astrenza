import Foundation
import NostrCrypto
import NostrKit

/// A request to a push server or to the bridge. Its headers and its body hold secrets, so none of it is printed.
public struct PushRequest: Sendable {
  public enum Method: String, Hashable, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
  }

  public let method: Method
  public let url: URL
  public private(set) var headers: [String: String] = [:]
  public let body: Data?

  init(_ method: Method, _ url: URL, _ body: PushJSON? = nil, token: String? = nil) {
    (self.method, self.url) = (method, url)
    self.body = body?.data
    if let token { headers["Authorization"] = "Bearer " + token }
  }

  /// What the account signs so that the server takes this from it (NIP-98, with NIP-WP's additions): this method, this
  /// address, this body, once. `now`: the server's time, as far as it is known.
  func draft(now: Int64) -> EventDraft {
    var tags: [Tag] = [["u", url.absoluteString], ["method", method.rawValue], ["d", Base64URL.random(16)]]
    if let body { tags.append(["payload", PushHash.hex(body)]) }
    return EventDraft(kind: EventDraft.pushRequestKind, content: "", tags: tags, createdAt: now)
  }

  /// With the signature in its header.
  func signed(by event: Event) -> PushRequest {
    var request = self
    request.headers["Authorization"] = "Nostr " + Data(event.rawJSON).base64EncodedString()
    return request
  }
}

extension EventDraft {
  /// NIP-98, "HTTP auth": what the account signs for a push server.
  public static let pushRequestKind = 27_235
}

extension PushRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "PushRequest(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// What came back.
public struct PushAnswer: Sendable {
  public let status: Int
  let json: PushJSON?
  let retryAfter: Int64?

  /// The header of an answer that is read, besides its body.
  public static let header = "Retry-After"
  /// More is no answer to anything the app asks.
  public static let maximumSize = 262_144

  public init(status: Int, body: Data, retryAfter: String? = nil) {
    self.status = status
    json = PushJSON(body)
    self.retryAfter = retryAfter.flatMap { Int64($0) }.map { min(max($0, 1), 86_400) }
  }

  public var refusal: PushRefusal { PushRefusal(self) }

  /// It is in trouble for now, or was asked too often: this says nothing of what is at the address.
  public var isPassing: Bool { [.away, .trouble, .rate].contains(refusal.reason) }

  /// To the end of a registration: it is gone, now or since longer, or this phone has no word in it any more.
  public var isEnded: Bool { status == 204 || status == 404 || needsSignature }

  /// To a handle that is given back: the bridge has it no more.
  public var isHandedBack: Bool { status == 204 || [.gone, .signature].contains(refusal.reason) }

  /// The token is worth nothing any more, by the server's own word and not by that of something in between: what goes on
  /// from here the account has to sign.
  var needsSignature: Bool {
    json?["error"]?.text.map(["not_found", "invalid_token", "endpoint_exists"].contains) ?? false
  }

  /// Taken, or refused in a way that the same again would be too.
  var isLastWord: Bool {
    200..<300 ~= status || [.request, .limit, .tooLarge].contains(refusal.reason)
  }
}

extension PushAnswer: CustomStringConvertible, CustomReflectable {
  public var description: String { "PushAnswer(\(status), hidden)" }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

/// Why a push server or the bridge said no: by its word, and where that says nothing by the status alone. What it wrote
/// for people is not shown: anybody could have written it.
public struct PushRefusal: Hashable, Sendable {
  public enum Reason: Hashable, Sendable {
    /// The signature or the secret was not taken.
    case signature
    /// Only whom its operator lets in.
    case closed
    case paid
    /// The registration, the handle or the address is not there, or no more.
    case gone
    /// The settings were changed since they were read.
    case generation
    /// The bridge has no proof yet, or the server did not take it.
    case proof
    /// The code from the background push was wrong or too old.
    case code
    /// The server does not send to this bridge.
    case bridge
    /// The server cannot ask the bridge, or the bridge cannot ask Apple.
    case away
    /// Apple refuses the bridge, or the bridge has no key for builds like this one: only its operator can mend it.
    case bridgeBroken
    /// Apple does not know this installation of the app, or not under this kind of build.
    case device
    case tooLarge
    /// A number the server allows is reached: another try changes nothing.
    case limit
    /// Too often: later.
    case rate
    /// The app asked for something the server does not have, or wrote it wrong.
    case request
    /// It is in trouble itself.
    case trouble
  }

  public let reason: Reason
  /// How many seconds it wants to be left alone.
  public let retryAfter: Int64?
  /// The server's clock, which it may tell of when it refuses a signature.
  let time: Int64?
  /// The number of the settings it has, when that is why.
  let generation: Int64?

  init(_ answer: PushAnswer) {
    let word = answer.json?["error"]?.text ?? ""
    reason = Self.words[word] ?? Self.statuses[answer.status] ?? (answer.status >= 500 ? .trouble : .request)
    retryAfter = answer.retryAfter
    time = reason == .signature ? answer.json?["time"]?.counted : nil
    generation = reason == .generation ? answer.json?["generation"]?.counted : nil
  }

  private static let words: [String: Reason] = [
    "bad_request": .request, "preference": .request, "too_many": .limit, "vapid_key": .request,
    "auth": .signature, "invalid_token": .signature, "origin_change_requires_nip98": .signature,
    "payment": .paid, "closed": .closed, "not_found": .gone, "generation": .generation, "gone": .gone,
    "endpoint_exists": .request, "too_large": .tooLarge, "endpoint": .bridge, "relay": .request,
    "bridge_proof": .proof, "limit": .limit, "rate": .rate, "bridge_unavailable": .away, "capacity": .limit,
    "internal": .trouble,
    // The bridge's own.
    "unverified": .proof, "challenge": .code, "proof_input": .request, "revoked": .gone, "device_token": .device,
    "vapid_public_key": .request, "environment": .request, "environment_unavailable": .bridgeBroken,
    "vendor_unavailable": .away, "vendor_rejected": .bridgeBroken,
  ]

  private static let statuses: [Int: Reason] = [
    401: .signature, 402: .paid, 403: .closed, 404: .gone, 410: .gone, 413: .tooLarge, 429: .rate, 503: .away,
  ]
}
