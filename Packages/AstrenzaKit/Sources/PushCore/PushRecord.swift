import Crypto
import Foundation
import NostrKit

/// Everything this phone has with one push server (docs/decisions/0006-keys-and-signing.md, "The keys of push servers"):
/// the keys its pushes are opened with, the handle the bridge gave out for it, and the accounts registered there. One
/// for each server, shared by the accounts, so that no two servers can tell that it is the same phone.
///
/// It goes into the Keychain as a whole (`stored`). Nothing of it is printed.
public struct PushRecord: Sendable {
  public let server: PushOrigin
  /// What the server called itself when it was asked last.
  public var name: String?
  let keys: PushKeys
  public internal(set) var handle: PushHandle?
  public internal(set) var registrations: [PublicKey: PushRegistration] = [:]

  /// With new keys.
  public init(server: PushOrigin) { self.init(server: server, keys: PushKeys()) }

  init(server: PushOrigin, keys: PushKeys) { (self.server, self.keys) = (server, keys) }

  /// Takes what a registration came to, and leaves what another one did meanwhile.
  public mutating func take(_ change: Change) {
    switch change {
    case .handle(let handle): self.handle = handle
    case .registration(let registration, let account): registrations[account] = registration
    case .name(let name): self.name = name
    }
  }

  public enum Change: Sendable {
    case handle(PushHandle?)
    case registration(PushRegistration?, PublicKey)
    case name(String?)
  }

  /// Whether the server could send something to this account.
  public func isOn(for account: PublicKey) -> Bool { registrations[account]?.id != nil }

  /// Forgets the accounts that are not on this device any more. Whether anybody is left.
  public mutating func keepOnly(_ accounts: some Collection<PublicKey>) -> Bool {
    registrations = registrations.filter { accounts.contains($0.key) }
    return !registrations.isEmpty
  }
}

/// The pair of keys and the secret a push is encrypted for (RFC 8291).
struct PushKeys: Sendable {
  let pair: P256.KeyAgreement.PrivateKey
  let secret: Data

  init() { (pair, secret) = (P256.KeyAgreement.PrivateKey(), PushRandom.bytes(16)) }

  init?(pair: Data, secret: Data) {
    guard secret.count == 16, let pair = try? P256.KeyAgreement.PrivateKey(rawRepresentation: pair) else { return nil }
    (self.pair, self.secret) = (pair, secret)
  }

  var point: PushPoint { PushPoint(pair.publicKey) }

  var json: PushJSON { ["p256dh": .text(point.text), "auth": .text(Base64URL.encode(secret))] }
}

/// The address the bridge gave out for one push server, which alone may send there.
public struct PushHandle: Hashable, Sendable {
  let id: String
  let secret: String
  /// Where the push server sends to, exactly as the bridge wrote it.
  let endpoint: String
  /// The push server's key it is for.
  let key: PushPoint
  let bridge: PushOrigin
  let environment: PushEnvironment
  /// Which device token the bridge has: its hash, since the token itself is nobody else's business.
  var device: String
  /// This phone showed that pushes for that token arrive here.
  var isVerified = false

  func isFor(_ key: PushPoint, _ build: PushBuild) -> Bool {
    self.key == key && bridge == build.bridge && environment == build.environment
  }
}

/// One account at one push server.
public struct PushRegistration: Hashable, Sendable {
  public enum Status: String, Hashable, Sendable {
    case active
    /// The server sends a code first, and nothing else until it comes back.
    case waiting = "pending_activation"
    /// Pushes do not arrive any more.
    case gone
  }

  /// Made here and kept before it is sent, so that an answer that got lost can be told from somebody else's change.
  let createID: String
  /// Nil until the server answered.
  public internal(set) var id: String?
  /// Lets this phone renew and end it, without asking the account's signer.
  var token: String?
  public internal(set) var status = Status.active
  public internal(set) var expiresAt: Int64?
  /// Counts the changes of the settings.
  var generation: Int64 = 0
  /// What the server tells of. Nil until it answered.
  public internal(set) var stored: PushWish?
  /// The dates of the account's lists the server has, by their kind.
  public internal(set) var lists: [Int: Int64] = [:]

  init(createID: String = Base64URL.random(16)) { self.createID = createID }

  /// The server took its code back.
  public func activated() -> PushRegistration {
    var registration = self
    registration.status = .active
    return registration
  }

  /// Nil when the answer is none.
  init?(_ json: PushJSON?, after sent: PushRegistration) {
    guard let id = json?["id"]?.text, !id.isEmpty, id.utf8.count <= 200,
      id.utf8.allSatisfy({ $0 != UInt8(ascii: "/") }), Base64URL.decode(id) != nil,
      let status = json?["status"]?.text.flatMap(Status.init), let token = json?["token"]?.text ?? sent.token,
      !token.isEmpty, token.utf8.count <= 1_000, !token.contains(where: \.isWhitespace)
    else { return nil }
    createID = sent.createID
    (self.id, self.token, self.status) = (id, token, status)
    expiresAt = json?["expires_at"]?.number
    generation = json?["generation"]?.number ?? 1
    stored = PushWish(json?["preferences"])
    for list in json?["lists"]?.list ?? [] {
      if let kind = list["kind"]?.number.flatMap({ Int(exactly: $0) }) { lists[kind] = list["created_at"]?.number }
    }
  }
}

// MARK: - As it is kept

private struct StoredHandle: Codable {
  let id, secret, endpoint, key, bridge: String
  let environment: PushEnvironment
  let device: String
  let isVerified: Bool
}

private struct StoredRegistration: Codable {
  let createID: String
  let id, token: String?
  let status: String
  let expiresAt: Int64?
  let generation: Int64
  let stored: PushJSON?
  let lists: [Int: Int64]
}

private struct StoredRecord: Codable {
  let server: String
  let name: String?
  let pair, secret: Data
  let handle: StoredHandle?
  let registrations: [String: StoredRegistration]
}

extension PushRecord {
  /// For the Keychain only, and in the package only: it holds the keys.
  package var stored: Data {
    let stored = StoredRecord(
      server: server.name, name: name, pair: keys.pair.rawRepresentation, secret: keys.secret,
      handle: handle.map {
        StoredHandle(
          id: $0.id, secret: $0.secret, endpoint: $0.endpoint, key: $0.key.text, bridge: $0.bridge.name,
          environment: $0.environment, device: $0.device, isVerified: $0.isVerified)
      },
      registrations: Dictionary(
        uniqueKeysWithValues: registrations.map { account, one in
          (
            account.hex,
            StoredRegistration(
              createID: one.createID, id: one.id, token: one.token, status: one.status.rawValue,
              expiresAt: one.expiresAt, generation: one.generation, stored: one.stored?.json, lists: one.lists)
          )
        }))
    guard let data = try? JSONEncoder().encode(stored) else { preconditionFailure("these values always encode") }
    return data
  }

  /// Nil when `data` is none. Without its keys a record is worth nothing; what else cannot be read is made anew.
  package init?(stored data: Data) {
    guard let stored = try? JSONDecoder().decode(StoredRecord.self, from: data), let server = PushOrigin(stored.server),
      let keys = PushKeys(pair: stored.pair, secret: stored.secret)
    else { return nil }
    self.init(server: server, keys: keys)
    name = stored.name
    handle = stored.handle.flatMap { one in
      guard let key = PushPoint(one.key), let bridge = PushOrigin(one.bridge) else { return nil }
      return PushHandle(
        id: one.id, secret: one.secret, endpoint: one.endpoint, key: key, bridge: bridge, environment: one.environment,
        device: one.device, isVerified: one.isVerified)
    }
    for (account, one) in stored.registrations {
      guard let account = PublicKey(hex: account) else { continue }
      var registration = PushRegistration(createID: one.createID)
      (registration.id, registration.token) = (one.id, one.token)
      registration.status = PushRegistration.Status(rawValue: one.status) ?? .gone
      (registration.expiresAt, registration.generation) = (one.expiresAt, one.generation)
      (registration.stored, registration.lists) = (one.stored.map { PushWish($0) }, one.lists)
      registrations[account] = registration
    }
  }
}

extension PushRecord: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "PushRecord(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

extension PushKeys: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  var description: String { "PushKeys(hidden)" }
  var debugDescription: String { description }
  var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

extension PushHandle: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "PushHandle(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}

extension PushRegistration: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "PushRegistration(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
