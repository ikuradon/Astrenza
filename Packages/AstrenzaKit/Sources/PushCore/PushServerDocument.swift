import Foundation
import NostrKit
import RelayCore
import SyncCore
import ZapCore

/// What a push server says of itself at `/.well-known/nostr-push.json` (NIP-WP, "Discovery"). Everything in it is a
/// stranger's word: lists are cut, a field of the wrong type is as good as missing.
public struct PushServerDocument: Hashable, Sendable {
  public enum Access: String, Hashable, Sendable {
    case open
    /// Only whom its operator lets in.
    case closed
    case paid
  }

  /// Why it cannot be read.
  public enum Unreadable: Error, Hashable, Sendable {
    /// There is no push server at the address.
    case notAPushServer
    /// A newer one than this app knows (the protocol: nobody registers there).
    case otherVersion
  }

  /// Where an endpoint may be (`push_origins`).
  struct Place: Hashable, Sendable {
    let pattern: String
    let wantsProof: Bool
  }

  public let origin: PushOrigin
  /// One line, as it may be shown.
  public let name: String?
  /// How to reach whoever runs it, in their words.
  public let contact: String?
  public let access: Access
  /// It opens relays chosen for each person, not only those it stands beside.
  public let watchesAnyRelay: Bool
  let api: String
  /// Its key for the push services, as it is compared and signed.
  let key: PushPoint
  let attachedRelays: Set<RelayURL>
  let hasFallback: Bool
  /// Nil: any place its own checks allow.
  let places: [Place]?
  let maximumBody: Int
  /// Of the relays somebody reads it watches this many, in the order of their list. Nil: it does not say.
  let maximumReadRelays: Int?
  /// Of the people whose new posts it tells of it takes so many.
  public let maximumPeople: Int
  let categories: Set<String>
  let optional: Set<String>
  let senders: Set<String>
  let features: Set<String>

  public static func address(of origin: PushOrigin) -> PushRequest? {
    origin.url("/.well-known/nostr-push.json").map { PushRequest(.get, $0) }
  }

  /// From the answer to `address(of:)`.
  public init(_ answer: PushAnswer, from origin: PushOrigin) throws(Unreadable) {
    guard answer.status == 200, let json = answer.json, let version = json["version"]?.text else {
      throw .notAPushServer
    }
    guard version == "1" else { throw .otherVersion }
    // Somewhere else the token of one server could be another's.
    guard let api = json["api"]?.text.flatMap(Self.base), PushOrigin(api) == origin,
      let key = json["vapid_public_key"]?.text.flatMap(PushPoint.init)
    else { throw .notAPushServer }
    self.origin = origin
    (self.api, self.key) = (api, key)
    name = json["name"]?.text.flatMap { ShownText.line($0, limit: 60) }
    contact = json["contact"]?.text.flatMap(Self.contact)
    // A word nobody knows is no invitation.
    access = json["access"]?.text.map { Access(rawValue: $0) ?? .closed } ?? .open
    watchesAnyRelay = json["watches_external"]?.isTrue == true
    attachedRelays = Set((json["attached_relays"]?.texts ?? []).compactMap(RouteDiscovery.usableRelay))
    hasFallback = json["fallback_relays"]?.texts.isEmpty == false
    places = json["push_origins"]?.list?.compactMap { place in
      place["origin"]?.text.map { Place(pattern: $0.lowercased(), wantsProof: place["proof"]?.isTrue == true) }
    }
    let limits = json["limits"]
    maximumBody = limits?["max_body_bytes"]?.number.flatMap { Int(exactly: $0) } ?? 524_288
    maximumReadRelays = limits?["max_read_relays"]?.number.flatMap { Int(exactly: $0) }.map { max($0, 0) }
    maximumPeople = limits?["max_authors"]?.number.flatMap { Int(exactly: $0) }.map { max($0, 0) } ?? .max
    let preferences = json["preferences"]
    categories = Set(preferences?["categories"]?.texts ?? [])
    optional = Set(preferences?["opt_in_categories"]?.texts ?? [])
    senders = Set(preferences?["from"]?.texts ?? [])
    features = Set(json["features"]?.texts ?? [])
  }

  /// Without the slash at its end, the paths begin with one.
  private static func base(_ text: String) -> String? {
    guard text.utf8.count <= 300, let url = URL(string: text, encodingInvalidCharacters: false),
      PublicURL.loadable(url) != nil, url.query == nil, url.fragment == nil
    else { return nil }
    return text.hasSuffix("/") ? String(text.dropLast()) : text
  }

  private static func contact(_ text: String) -> String? {
    ShownText.line(text.hasPrefix("mailto:") ? String(text.dropFirst(7)) : text, limit: 100)
  }

  // MARK: The bridge

  /// Whether it sends to this bridge at all (NIP-WP, "A bridge nobody listed").
  func takes(_ bridge: PushOrigin) -> Bool {
    places == nil || place(of: bridge) != nil || features.contains("bridges")
  }

  /// Whether it wants the bridge's word that the handle is this account's.
  func wantsProof(from bridge: PushOrigin) -> Bool {
    place(of: bridge)?.wantsProof ?? features.contains("bridges")
  }

  /// It takes the proof that does not tell the bridge whose phone it is.
  var takesBlindedProof: Bool { features.contains("blinded_proof") }

  /// Who registers there tells the bridge whose phone it is.
  func tells(_ bridge: PushOrigin) -> Bool { wantsProof(from: bridge) && !takesBlindedProof }

  /// An exact entry wins over one with a star, a longer end over a shorter.
  private func place(of bridge: PushOrigin) -> Place? {
    if let exact = places?.first(where: { $0.pattern == bridge.string }) { return exact }
    guard bridge.hasUsualPort else { return nil }
    return places?
      .filter { place in
        guard place.pattern.hasPrefix(Self.star) else { return false }
        let end = place.pattern.dropFirst(Self.star.count)
        return end.contains(".") && !end.contains(where: { ":/".contains($0) }) && bridge.host.hasSuffix(".\(end)")
      }
      .max { $0.pattern.count < $1.pattern.count }
  }

  private static let star = "https://*."
}
