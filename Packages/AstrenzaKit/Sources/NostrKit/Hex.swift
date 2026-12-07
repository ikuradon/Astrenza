/// Lowercase hex helpers. Nostr requires lowercase hex for ids, public keys and signatures (NIP-01).
public enum Hex {
  static let digits: [UInt8] = Array("0123456789abcdef".utf8)

  /// The value of a lowercase hex digit, or nil.
  static func nibble(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
    default: nil
    }
  }

  /// The value of an uppercase hex digit, or nil (JSON `\u` escapes allow both cases).
  static func upperNibble(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
    default: nil
    }
  }

  /// Lowercase hex for the bytes.
  public static func encode(_ bytes: some Sequence<UInt8>) -> String {
    var output: [UInt8] = []
    for byte in bytes {
      output.append(digits[Int(byte >> 4)])
      output.append(digits[Int(byte & 0x0F)])
    }
    return String(validating: output, as: UTF8.self) ?? ""
  }

  /// Bytes of a lowercase hex string; nil for odd length, uppercase or any other character.
  public static func decode(_ string: String) -> [UInt8]? {
    let utf8 = Array(string.utf8)
    guard utf8.count.isMultiple(of: 2) else { return nil }
    var output: [UInt8] = []
    output.reserveCapacity(utf8.count / 2)
    var index = 0
    while index < utf8.count {
      guard let high = nibble(utf8[index]), let low = nibble(utf8[index + 1]) else { return nil }
      output.append(high << 4 | low)
      index += 2
    }
    return output
  }

  /// True when the string is lowercase hex of exactly `byteCount` bytes.
  public static func isLowercase(_ string: String, byteCount: Int) -> Bool {
    string.utf8.count == byteCount * 2 && string.utf8.allSatisfy { nibble($0) != nil }
  }
}

/// A 32-byte event id (the SHA-256 of the NIP-01 serialization).
public struct EventID: Hashable, Comparable, Sendable, CustomStringConvertible {
  public static let byteCount = 32
  /// The lowercase hex form (always valid).
  public let hex: String

  /// Accepts only lowercase hex of exactly 32 bytes.
  public init?(hex: String) {
    guard Hex.isLowercase(hex, byteCount: Self.byteCount) else { return nil }
    self.hex = hex
  }

  public init?(bytes: some Collection<UInt8>) {
    guard bytes.count == Self.byteCount else { return nil }
    hex = Hex.encode(bytes)
  }

  public var bytes: [UInt8] { Hex.decode(hex) ?? [] }

  public var description: String { hex }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.hex < rhs.hex }
}

/// A 32-byte x-only public key (BIP-340).
public struct PublicKey: Hashable, Comparable, Sendable, CustomStringConvertible {
  public static let byteCount = 32
  /// The lowercase hex form (always valid).
  public let hex: String

  /// Accepts only lowercase hex of exactly 32 bytes.
  public init?(hex: String) {
    guard Hex.isLowercase(hex, byteCount: Self.byteCount) else { return nil }
    self.hex = hex
  }

  public init?(bytes: some Collection<UInt8>) {
    guard bytes.count == Self.byteCount else { return nil }
    hex = Hex.encode(bytes)
  }

  public var bytes: [UInt8] { Hex.decode(hex) ?? [] }

  public var description: String { hex }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.hex < rhs.hex }
}

/// A 64-byte BIP-340 Schnorr signature.
public struct Signature: Hashable, Comparable, Sendable, CustomStringConvertible {
  public static let byteCount = 64
  /// The lowercase hex form (always valid).
  public let hex: String

  /// Accepts only lowercase hex of exactly 64 bytes.
  public init?(hex: String) {
    guard Hex.isLowercase(hex, byteCount: Self.byteCount) else { return nil }
    self.hex = hex
  }

  public init?(bytes: some Collection<UInt8>) {
    guard bytes.count == Self.byteCount else { return nil }
    hex = Hex.encode(bytes)
  }

  public var bytes: [UInt8] { Hex.decode(hex) ?? [] }

  public var description: String { hex }

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.hex < rhs.hex }
}
