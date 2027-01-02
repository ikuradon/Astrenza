import AlertCore
import Crypto
import Foundation
import NostrKit

/// Everything this phone has with one push server (docs/decisions/0006-keys-and-signing.md, "The keys of push servers"):
/// the keys its pushes are opened with, the handle the bridge gave out for it, the accounts registered there, and the
/// registrations it still has to end. One for each server, shared by the accounts, so that no two servers can tell that
/// it is the same phone.
///
/// It goes into the Keychain as a whole (`stored`). Nothing of it is printed.
public struct PushRecord: Sendable {
  public let server: PushOrigin
  /// What the server called itself when it was asked last.
  public var name: String?
  private(set) var keys: PushKeys
  public internal(set) var handle: PushHandle?
  /// Those before it, until the bridge took them back: whoever has the key one was made for could still send to it.
  private var former: [PushHandle] = []
  public internal(set) var registrations: [PublicKey: PushRegistration] = [:]
  public private(set) var leaving: [PushLeaving] = []

  /// With new keys.
  public init(server: PushOrigin) { self.init(server: server, keys: PushKeys()) }

  init(server: PushOrigin, keys: PushKeys) { (self.server, self.keys) = (server, keys) }

  /// Before an account registers. Where nobody is registered it gets keys of its own, and the handle of those that left
  /// is gone already (`take`): the server cannot tell by them that it is the same phone.
  public mutating func renewKeys() { if registrations.isEmpty { keys = PushKeys() } }

  /// Takes what a registration came to, and leaves what another one did meanwhile.
  public mutating func take(_ change: Change) {
    switch change {
    case .handle(let new):
      if let handle, handle.id != new.id { former.append(handle) }
      handle = new
    case .givenBack(let old):
      if handle?.id == old.id { handle = nil }
      former.removeAll { $0.id == old.id }
    case .registration(let registration, let account): take(registration, of: account)
    case .name(let name): self.name = name
    case .left(let one): leaving.removeAll { $0 == one }
    }
  }

  private mutating func take(_ registration: PushRegistration?, of account: PublicKey) {
    let old = registrations[account]
    registrations[account] = registration
    // The server has it again, under a new token.
    if let id = registration?.id { leaving.removeAll { $0.id == id } }
    if let old, old.id != registration?.id, let leaving = PushLeaving(old) { self.leaving.append(leaving) }
    if old != nil, registrations.isEmpty, let handle {
      former.append(handle)
      self.handle = nil
    }
    // It was on its way with the address of the others when the last of them left.
    if handle == nil, let used = former.firstIndex(where: { $0.id == registration?.handle }) {
      handle = former.remove(at: used)
    }
  }

  public enum Change: Sendable {
    case handle(PushHandle)
    /// The bridge has it no more, and hands nothing on from there.
    case givenBack(PushHandle)
    /// Nil: nobody wants it any more. What the server has of it is still to be ended (`leaving`).
    case registration(PushRegistration?, PublicKey)
    case name(String?)
    /// The server ended it, or its time is over.
    case left(PushLeaving)
  }

  /// Whether the server could send something to this account.
  public func isOn(for account: PublicKey) -> Bool {
    registrations[account].map { $0.id != nil && !$0.hasStopped } ?? false
  }

  /// `keepOnly` would change something.
  public func hasOthers(than accounts: some Collection<PublicKey>) -> Bool {
    registrations.isEmpty || registrations.contains { $0.value.id == nil || !accounts.contains($0.key) }
  }

  /// At a launch: an account that is not on this device any more wants nothing here, and neither does a registration no
  /// server answered to, which nobody waits for now. False: nothing is left, not even to end.
  public mutating func keepOnly(_ accounts: some Collection<PublicKey>) -> Bool {
    for (account, registration) in registrations where registration.id == nil || !accounts.contains(account) {
      take(.registration(nil, account))
    }
    return !isOver
  }

  /// Nobody wants anything here, and nothing is to be ended: the keys can go.
  public var isOver: Bool { registrations.isEmpty && leaving.isEmpty && handle == nil && former.isEmpty }

  /// What the bridge is to take back, as the server sends nobody's pushes there. Where the server gave out another key,
  /// its registrations move to another address one by one, and need the old one until then.
  public var unused: [PushHandle] {
    let used = registrations.values.filter { !$0.hasStopped }.map(\.handle)
    return former.filter { !used.contains($0.id) } + (registrations.isEmpty ? handle.map { [$0] } ?? [] : [])
  }

  /// Whether pushes of this account may have lost their way, or nobody looked for a day. `device`: Apple's name for this
  /// phone now, if it is known.
  public func needsMending(for account: PublicKey, device: String?, at now: Int64) -> Bool {
    guard let registration = registrations[account], registration.id != nil, registration.status != .ended else {
      return false
    }
    guard let handle, handle.isVerified, registration.handle == handle.id, registration.status != .gone else {
      return true
    }
    return !handle.wasChecked(at: now) || device.map { PushHandle.fingerprint($0) != handle.device } == true
  }
}

/// A registration nobody wants any more, until its server ended it or its time there is over. Whose it was is not in it.
public struct PushLeaving: Hashable, Sendable {
  let id: String
  let token: String
  let until: Int64

  init(id: String, token: String, until: Int64) { (self.id, self.token, self.until) = (id, token, until) }

  /// Nil for one no server knows of.
  init?(_ registration: PushRegistration) {
    guard let id = registration.id, let token = registration.token else { return nil }
    self.init(id: id, token: token, until: registration.ends)
  }

  /// The server forgot it by itself.
  public func isOver(at now: Int64) -> Bool { until <= now }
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
  /// When the bridge said last that it has it.
  var checkedAt: Int64

  /// Once a day: a bridge forgets a handle it does not hear of, and its silence must not be found out by missing pushes.
  func wasChecked(at now: Int64) -> Bool { checkedAt > now - 86_400 }

  /// Nobody uses it, and the bridge did not take it back for so long that it forgot it by itself.
  public func isOver(at now: Int64) -> Bool { checkedAt <= now - PushRegistration.month }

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
    /// Pushes do not arrive any more. Another address mends it.
    case gone
    /// The server has it no more, or not under this token: only another signature makes it anew.
    case ended
  }

  /// Made here and kept before it is sent, so that an answer that got lost can be told from somebody else's change.
  let createID: String
  /// Nil until the server answered.
  public internal(set) var id: String?
  /// Lets this phone renew and end it, without asking the account's signer.
  var token: String?
  /// The handle the server sends to, by its name at the bridge.
  var handle: String?
  public internal(set) var status = Status.active
  public internal(set) var expiresAt: Int64?
  /// When the server said last how long it keeps it.
  var renewedAt: Int64 = 0
  /// Counts the changes of the settings.
  var generation: Int64 = 0
  /// What the server tells of, as it says itself. Nil until it answered.
  public internal(set) var stored: PushWish?
  /// Of what needs a yes of its own (`PushWish.agreed`), what the account signed for and the server took. Only for these
  /// it is handed more than its page says for everything else: its own word is no yes.
  public internal(set) var agreed: Set<AlertKind> = []
  /// The dates of the account's lists the server has, by their kind.
  public internal(set) var lists: [Int: Int64] = [:]
  /// Whose new posts the server was told to look for: a hash of them, as it does not say whom it has.
  var people: String?
  /// It was told of them since it stored its settings.
  public var knowsPeople: Bool { people != nil }

  static let month: Int64 = 30 * 86_400
  /// No server keeps one longer without a word of this phone, whatever it says: this phone would not stop asking either.
  private static let longest: Int64 = 365 * 86_400

  init(createID: String = Base64URL.random(16)) { self.createID = createID }

  /// The server took its code back.
  public func activated() -> PushRegistration {
    var registration = self
    registration.status = .active
    return registration
  }

  /// Nothing comes any more until the account signs again, or its way here is mended.
  public var hasStopped: Bool { status == .gone || status == .ended }

  /// When the server forgets it unless it hears of this phone.
  var ends: Int64 { min(expiresAt ?? renewedAt + Self.month, renewedAt + Self.longest) }

  /// Nil when the answer is none. `wish`: what was signed for.
  init?(_ json: PushJSON?, after sent: PushRegistration, to handle: PushHandle?, for wish: PushWish, at now: Int64) {
    guard let id = json?["id"]?.text, !id.isEmpty, id.utf8.count <= 200,
      id.utf8.allSatisfy({ $0 != UInt8(ascii: "/") }), Base64URL.decode(id) != nil,
      let status = json?["status"]?.text.flatMap(Status.init), let token = json?["token"]?.text ?? sent.token,
      !token.isEmpty, token.utf8.count <= 1_000, !token.contains(where: \.isWhitespace)
    else { return nil }
    createID = sent.createID
    (self.id, self.token, self.status) = (id, token, status)
    (self.handle, renewedAt) = (handle?.id ?? sent.handle, now)
    expiresAt = json?["expires_at"]?.counted
    generation = json?["generation"]?.counted ?? 1
    let stored = PushWish(json?["preferences"])
    (self.stored, agreed) = (stored, wish.agreed.intersection(stored.agreed))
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
  let checkedAt: Int64

  init(_ handle: PushHandle) {
    (id, secret, endpoint) = (handle.id, handle.secret, handle.endpoint)
    (key, bridge, environment) = (handle.key.text, handle.bridge.name, handle.environment)
    (device, isVerified, checkedAt) = (handle.device, handle.isVerified, handle.checkedAt)
  }

  var handle: PushHandle? {
    guard let key = PushPoint(key), let bridge = PushOrigin(bridge) else { return nil }
    return PushHandle(
      id: id, secret: secret, endpoint: endpoint, key: key, bridge: bridge, environment: environment, device: device,
      isVerified: isVerified, checkedAt: checkedAt)
  }
}

private struct StoredRegistration: Codable {
  let createID: String
  let id, token, handle, people: String?
  let status: String
  let expiresAt: Int64?
  let renewedAt, generation: Int64
  let stored: PushJSON?
  let agreed: [String]?
  let lists: [Int: Int64]
}

private struct StoredLeaving: Codable {
  let id, token: String
  let until: Int64
}

private struct StoredRecord: Codable {
  let server: String
  let name: String?
  let pair, secret: Data
  let handle: StoredHandle?
  let former: [StoredHandle]
  let registrations: [String: StoredRegistration]
  let leaving: [StoredLeaving]
}

extension PushRecord {
  /// For the Keychain only, and in the package only: it holds the keys.
  package var stored: Data {
    let stored = StoredRecord(
      server: server.name, name: name, pair: keys.pair.rawRepresentation, secret: keys.secret,
      handle: handle.map(StoredHandle.init), former: former.map(StoredHandle.init),
      registrations: Dictionary(
        uniqueKeysWithValues: registrations.map { account, one in
          (
            account.hex,
            StoredRegistration(
              createID: one.createID, id: one.id, token: one.token, handle: one.handle, people: one.people,
              status: one.status.rawValue, expiresAt: one.expiresAt, renewedAt: one.renewedAt,
              generation: one.generation, stored: one.stored?.json, agreed: one.agreed.map(\.rawValue).sorted(),
              lists: one.lists)
          )
        }), leaving: leaving.map { StoredLeaving(id: $0.id, token: $0.token, until: $0.until) })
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
    (handle, former) = (stored.handle?.handle, stored.former.compactMap(\.handle))
    leaving = stored.leaving.map { PushLeaving(id: $0.id, token: $0.token, until: $0.until) }
    for (account, one) in stored.registrations {
      guard let account = PublicKey(hex: account) else { continue }
      var registration = PushRegistration(createID: one.createID)
      (registration.id, registration.token, registration.handle) = (one.id, one.token, one.handle)
      (registration.people, registration.renewedAt) = (one.people, one.renewedAt)
      registration.status = PushRegistration.Status(rawValue: one.status) ?? .gone
      (registration.expiresAt, registration.generation) = (one.expiresAt, one.generation)
      (registration.stored, registration.lists) = (one.stored.map { PushWish($0) }, one.lists)
      registration.agreed = Set((one.agreed ?? []).compactMap(AlertKind.init))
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

extension PushLeaving: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "PushLeaving(hidden)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<Mirror.Child>()) }
}
