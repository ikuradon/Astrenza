import AlertCore
import Foundation
import NostrKit

/// What a push server says, opened (NIP-WP, "Payload"). All of it is that server's word: it makes the words of a
/// notification and nothing else. What a tap opens is fetched from the account's relays and checked like any post.
struct PushMessage: Hashable, Sendable {
  enum Content: Hashable, Sendable {
    /// The code it waits for before it sends anything else.
    case activation(String)
    /// The registration ends soon.
    case expiring
    /// Something came, with its number when several were held back.
    case wake(Int?)
    case test
    case event(Event)
    /// Of a later version, or a kind of news this one does not know.
    case unknown
  }

  struct Event: Hashable, Sendable {
    let id: EventID
    let kind: AlertKind
    let date: Int64?
    /// These only where everybody may read the event.
    let person: PublicKey?
    let text: AlertText?
    let satoshis: Int64
  }

  /// For whom it is, and by which registration.
  let account: PublicKey
  let registration: String
  let content: Content

  /// Nil when it does not even say that.
  init?(_ plain: Data) {
    guard let json = PushJSON(plain), let account = json["to"]?.text.flatMap(PublicKey.init(hex:)),
      let registration = json["sub"]?.text, !registration.isEmpty, registration.utf8.count <= 200
    else { return nil }
    (self.account, self.registration) = (account, registration)
    content = json["v"] == .number(1) ? Self.content(json) : .unknown
  }

  /// In the protocol's order.
  private static func content(_ json: PushJSON) -> Content {
    if let code = json["activation"] {
      guard let code = code.text, !code.isEmpty, code.utf8.count <= 200 else { return .unknown }
      return .activation(code)
    }
    if json["expiring"] != nil { return .expiring }
    if json["wake"]?.isTrue == true {
      return .wake(json["count"]?.number.flatMap { 1...9_999 ~= $0 ? Int($0) : nil })
    }
    let category = json["category"]?.text
    if category == "test" { return .test }
    guard let id = json["id"]?.text.flatMap(EventID.init(hex:)),
      let kind = AlertKind.allCases.first(where: { $0.pushCategory == category })
    else { return .unknown }
    // The protocol forbids more of a message than that it came, so nothing more of one is read.
    let isMessage = kind == .message
    return .event(
      Event(
        id: id, kind: kind, date: isMessage ? nil : json["created_at"]?.number,
        person: isMessage ? nil : json["from"]?.text.flatMap(PublicKey.init(hex:)),
        text: isMessage ? nil : json["preview"]?.text.flatMap { AlertText($0) },
        satoshis: kind == .zap ? json["amount"]?.number.map { min(max($0, 0), Self.allBitcoin) } ?? 0 : 0))
  }

  private static let allBitcoin: Int64 = 21_000_000 * 100_000_000
}
