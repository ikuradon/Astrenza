import Foundation
import NostrKit

/// The bridge's side (private to the app and its bridge; the protocol's guide, section 3).
extension PushRequest {
  static func handle(_ build: PushBuild, device: String, for key: PushPoint) -> PushRequest? {
    build.bridge.url("/v1/handles").map {
      PushRequest(
        .post, $0,
        [
          "environment": .text(build.environment.rawValue), "device_token": .text(device),
          "vapid_public_key": .text(key.text),
        ])
    }
  }

  static func verify(_ handle: PushHandle, code: String) -> PushRequest? {
    handle.request(.post, "/verify", ["code": .text(code)])
  }

  static func token(_ handle: PushHandle, device: String) -> PushRequest? {
    handle.request(.put, "/token", ["device_token": .text(device)])
  }

  /// `recipient`: with `isBlinded` the hash in its place.
  static func proof(_ handle: PushHandle, recipient: String, isBlinded: Bool, keys: PushKeys) -> PushRequest? {
    handle.request(
      .post, "/proof",
      [isBlinded ? "recipient_hash" : "recipient": .text(recipient), "p256dh": .text(keys.point.text)])
  }

  /// Gives the handle back: nothing is handed on to this phone by it any more.
  public static func giveUp(_ handle: PushHandle) -> PushRequest? { handle.request(.delete, "") }
}

extension PushHandle {
  fileprivate func request(_ method: PushRequest.Method, _ path: String, _ body: PushJSON? = nil) -> PushRequest? {
    bridge.url("/v1/handles/\(id)\(path)").map { PushRequest(method, $0, body, token: secret) }
  }

  /// Nil when the answer holds none for what was asked: the push server would be told to send somewhere else.
  init?(_ answer: PushAnswer, for key: PushPoint, _ build: PushBuild, device: String, at now: Int64) {
    guard answer.status == 201, let json = answer.json, let id = json["handle"]?.text,
      let secret = json["handle_secret"]?.text,
      let endpoint = json["endpoint"]?.text, json["vapid_public_key"]?.text.flatMap(PushPoint.init) == key,
      !id.isEmpty, id.utf8.count <= 200, id.utf8.allSatisfy(Self.isPlain), !secret.isEmpty, secret.utf8.count <= 1_000,
      secret.utf8.allSatisfy(Self.isPlain), endpoint.utf8.count <= 1_000,
      URL(string: endpoint, encodingInvalidCharacters: false) != nil, endpoint.hasPrefix(build.bridge.string + "/")
    else { return nil }
    self.init(
      id: id, secret: secret, endpoint: endpoint, key: key, bridge: build.bridge, environment: build.environment,
      device: Self.fingerprint(device), checkedAt: now)
  }

  static func fingerprint(_ device: String) -> String { PushHash.hex(Array(device.utf8)) }

  /// It becomes a part of an address or of a header.
  private static func isPlain(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
      true
    default: false
    }
  }
}

/// Where a push server sends to, what it encrypts with, and the bridge's word for it.
struct PushPlace {
  let handle: PushHandle
  let keys: PushKeys
  let proof: PushProof?
}

/// The push server's side (NIP-WP, "Registration API"). What the account signs comes without a header here.
extension PushServerDocument {
  func register(
    _ registration: PushRegistration, at place: PushPlace, wish: PushWish, lists: [Event]
  ) -> PushRequest? {
    var body: [String: PushJSON] = [
      "endpoint": .text(place.handle.endpoint), "keys": place.keys.json, "vapid_public_key": .text(key.text),
      // The app's name says no more than the bridge in the endpoint does.
      "label": "Astrenza", "create_id": .text(registration.createID), "preferences": wish.json,
      "relays": relays(for: wish),
    ]
    if !lists.isEmpty { body["lists"] = .list(lists.compactMap(Self.list)) }
    if let proof = place.proof { body["bridge_proof"] = proof.json }
    return url("/subscriptions").map { PushRequest(.post, $0, .object(body)) }
  }

  func change(_ registration: PushRegistration, to wish: PushWish) -> PushRequest? {
    registration.id.flatMap { url("/subscriptions/\($0)") }.map {
      PushRequest(
        .patch, $0,
        [
          "generation": .number(registration.generation + 1), "preferences": wish.json, "relays": relays(for: wish),
        ])
    }
  }

  /// Another address of this phone, in the place of the one the server has.
  func move(_ registration: PushRegistration, to place: PushPlace) -> PushRequest? {
    var body: [String: PushJSON] = [
      "endpoint": .text(place.handle.endpoint), "keys": place.keys.json, "vapid_public_key": .text(key.text),
    ]
    if let proof = place.proof { body["bridge_proof"] = proof.json }
    return bearer(.put, "/endpoint", registration, .object(body))
  }

  /// What keeps a registration going.
  public func request(_ upkeep: PushUpkeep, for registration: PushRegistration) -> PushRequest? {
    switch upkeep {
    case .renew: bearer(.post, "/renew", registration, [:])
    case .code: test(registration)
    case .list(let list): Self.list(list).flatMap { bearer(.post, "/lists", registration, ["lists": .list([$0])]) }
    case .people(let people):
      bearer(
        .put, "/authors", registration,
        ["authors": .list(people.prefix(maximumPeople).map { PushJSON.text($0.hex) })])
    }
  }

  /// The account's own copy of a message it wrote on this phone, before a relay has it: it is no news here.
  public func keepQuiet(about copy: EventID, _ registration: PushRegistration) -> PushRequest? {
    bearer(.post, "/suppress", registration, ["ids": .list([.text(copy.hex)])])
  }

  /// Gives the server the code back that it sent by push.
  public func activate(_ registration: PushRegistration, code: String) -> PushRequest? {
    bearer(.post, "/activate", registration, ["code": .text(code)])
  }

  /// Has the server send its first push again, with the code.
  func test(_ registration: PushRegistration) -> PushRequest? { bearer(.post, "/test", registration) }

  /// The server forgets the registration and everything it had with it.
  public func end(_ leaving: PushLeaving) -> PushRequest? {
    url("/subscriptions/\(leaving.id)").map { PushRequest(.delete, $0, token: leaving.token) }
  }

  private func bearer(
    _ method: PushRequest.Method, _ path: String, _ registration: PushRegistration, _ body: PushJSON? = nil
  ) -> PushRequest? {
    guard let id = registration.id, let token = registration.token else { return nil }
    return url("/subscriptions/\(id)\(path)").map { PushRequest(method, $0, body, token: token) }
  }

  /// The relays it stands beside, and where it may open others those the account reads, and with messages those its
  /// messages come to.
  private func relays(for wish: PushWish) -> PushJSON {
    [
      "attached": .flag(!attachedRelays.isEmpty), "nip65_read": .flag(watchesAnyRelay),
      "dm_relays": .flag(watchesAnyRelay && wish.kinds.contains(.message)),
      "fallback": .flag(watchesAnyRelay && hasFallback),
    ]
  }

  private func url(_ path: String) -> URL? { URL(string: api + path) }

  /// As the account signed it.
  private static func list(_ event: Event) -> PushJSON? { PushJSON(Data(event.rawJSON)) }
}
