import Foundation
import NostrKit

/// Events for the home source's tests, unsigned: the materializer reads stored events and checks no signature (the
/// store only holds verified ones). Keys and ids are synthetic.
nonisolated enum HomeFixtures {
  static func key(_ number: Int) -> PublicKey {
    guard let key = PublicKey(hex: String(format: "%064lx", 0xA000 + number)) else { preconditionFailure("key") }
    return key
  }

  private static var signature: Signature {
    guard let signature = Signature(hex: String(repeating: "0", count: 128)) else { preconditionFailure("signature") }
    return signature
  }

  /// An event whose id is derived from its fields' text (unique per fixture), not computed per NIP-01.
  static func event(
    _ author: PublicKey, _ second: Int64, kind: Int = 1, tags: [NostrKit.Tag] = [], content: String = ""
  ) -> Event {
    let text = content.isEmpty && kind == 1 ? "note \(second)" : content
    let seed = "\(author.hex)|\(second)|\(kind)|\(tags.map(\.fields))|\(text)"
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    var hex = ""
    for round in 0..<4 {
      for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
      hash = (hash ^ UInt64(round)) &* 0x100_0000_01b3
      hex += String(format: "%016llx", hash)
    }
    guard let id = EventID(hex: hex) else { preconditionFailure("id") }
    return Event(id: id, pubkey: author, createdAt: second, kind: kind, tags: tags, content: text, sig: signature)
  }

  static func deletion(_ author: PublicKey, _ second: Int64, of ids: [EventID]) -> Event {
    event(author, second, kind: 5, tags: ids.map { ["e", $0.hex] })
  }

  static func profile(_ author: PublicKey, _ second: Int64, name: String) -> Event {
    event(author, second, kind: 0, content: "{\"name\":\"\(name)\"}")
  }
}
