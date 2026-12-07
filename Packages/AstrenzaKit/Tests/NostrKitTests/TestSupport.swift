@testable import NostrKit

/// Synthetic placeholders for decoding tests; nothing here is signed or real (R12).
enum Synthetic {
  static let pubkeyA = value(PublicKey.init(hex:), "a1", 32)
  static let pubkeyB = value(PublicKey.init(hex:), "b2", 32)
  static let idA = value(EventID.init(hex:), "0a", 32)
  static let idB = value(EventID.init(hex:), "0b", 32)
  static let idC = value(EventID.init(hex:), "0c", 32)
  static let sig = value(Signature.init(hex:), "5e", 64)

  /// A hex value made of one repeated byte.
  static func value<T>(_ make: (String) -> T?, _ byte: String, _ count: Int) -> T {
    guard let value = make(String(repeating: byte, count: count)) else { preconditionFailure("bad synthetic hex") }
    return value
  }

  static func event(
    id: EventID = idA, pubkey: PublicKey = pubkeyA, createdAt: Int64 = 1_700_000_000, kind: Int = 1,
    tags: [NostrKit.Tag] = [], content: String = "hello"
  ) -> Event {
    Event(id: id, pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content, sig: sig)
  }
}

/// Deterministic generator for the malformed-input tests (SplitMix64), so a failing seed reproduces.
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}

extension Array where Element == UInt8 {
  var utf8String: String { String(validating: self, as: UTF8.self) ?? "" }
}
