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

  /// It is in trouble or full for now, or was asked too often: this says nothing of what is at the address.
  public var isPassing: Bool { [.away, .trouble, .rate, .full].contains(refusal.reason) }

  /// The protocol's word for what went wrong. Without one it may be the page of something in between, which knows
  /// nothing of what is registered.
  var word: String? { json?["error"]?.text }

  /// To the end of a registration: it is gone, now or since longer. A token the server does not take says nothing of
  /// that: it may have given out another one in an answer that got lost.
  public var isEnded: Bool { status == 204 || word == "not_found" }

  /// To a change: the server has the registration no more, or gave up on this phone. Something in between may say "Not
  /// Found" in the same place.
  var saysGone: Bool { word == "not_found" || word == "gone" }

  /// To a handle: the bridge has it no more, now (`revoked`) or since longer (`auth`, as for any it does not know).
  public var isHandedBack: Bool { status == 204 || word == "revoked" || word == "auth" }

  /// The token is worth nothing any more: what goes on from here the account has to sign.
  var needsSignature: Bool { word.map(["not_found", "invalid_token", "endpoint_exists"].contains) ?? false }

  /// Taken, or refused in a way that the same again would be too: by a word of the protocol that says so, or as too
  /// large. Any other refusal may come from something in between, or be over the next time.
  var isLastWord: Bool {
    200..<300 ~= status || status == 413 || word.map(Self.lastWords.contains) == true
  }

  private static let lastWords = ["bad_request", "preference", "relay", "too_many", "limit", "too_large"]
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
    /// A number the server allows an account is reached: another try changes nothing.
    case limit
    /// It has no room for anybody at the moment.
    case full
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
    reason =
      answer.word.flatMap { Self.words[$0] } ?? Self.statuses[answer.status]
      ?? (answer.status >= 500 ? .trouble : .request)
    retryAfter = answer.retryAfter
    time = reason == .signature ? answer.json?["time"]?.counted : nil
    generation = reason == .generation ? answer.json?["generation"]?.counted : nil
  }

  private static let words: [String: Reason] = [
    "bad_request": .request, "preference": .request, "too_many": .limit, "vapid_key": .request,
    "auth": .signature, "invalid_token": .signature, "origin_change_requires_nip98": .signature,
    "payment": .paid, "closed": .closed, "not_found": .gone, "generation": .generation, "gone": .gone,
    "endpoint_exists": .request, "too_large": .tooLarge, "endpoint": .bridge, "relay": .request,
    "bridge_proof": .proof, "limit": .limit, "rate": .rate, "bridge_unavailable": .away, "capacity": .full,
    "internal": .trouble,
    // The bridge's own.
    "unverified": .proof, "challenge": .code, "proof_input": .request, "revoked": .gone, "device_token": .device,
    "vapid_public_key": .request, "environment": .request, "environment_unavailable": .bridgeBroken,
    "vendor_unavailable": .away, "vendor_rejected": .bridgeBroken,
  ]

  private static let statuses: [Int: Reason] = [
    401: .signature, 402: .paid, 403: .closed, 404: .gone, 408: .trouble, 410: .gone, 413: .tooLarge, 425: .trouble,
    429: .rate, 503: .away,
  ]
}
