import Foundation
import NostrKit

@testable import Astrenza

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

  /// One post of every row kind and part: text, media with and without `dim`, several media, a link, a quote, a
  /// content warning, and a repost.
  static func everyKind(_ author: PublicKey, from second: Int64) -> [Event] {
    let target = event(key(99), second - 1_000, content: "a reposted note")
    return [
      event(author, second, content: "plain text"),
      event(
        author, second - 1, tags: [["imeta", "url https://media.example.com/a.jpg", "dim 1200x800"]],
        content: "one image https://media.example.com/a.jpg"),
      event(author, second - 2, content: "a video without dim https://media.example.com/b.mp4"),
      event(
        author, second - 3, content: "two https://media.example.com/c.png https://media.example.com/d.png"),
      event(author, second - 4, content: "a link https://example.com/page"),
      event(author, second - 5, tags: [["q", target.id.hex]], content: "a quote"),
      event(author, second - 6, tags: [["content-warning", "spoiler"]], content: "covered"),
      event(author, second - 7, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]]),
      target,
    ]
  }
}
