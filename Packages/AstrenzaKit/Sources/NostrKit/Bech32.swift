/// Bech32 (BIP-173, not bech32m) as NIP-19 uses it, with NIP-19's 5000-character limit instead of BIP-173's 90.
/// In the package only for `SecretKey(nsec:)` and what Lightning writes in the same form (`ZapCore`); everything else
/// decodes through `NIP19Entity`.
package enum Bech32 {
  static let charset: [UInt8] = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
  static let maxLength = 5000

  private static let reverseCharset: [UInt8: UInt8] = Dictionary(
    uniqueKeysWithValues: charset.enumerated().map { ($0.element, UInt8($0.offset)) })

  private static func polymod(_ values: [UInt8]) -> UInt32 {
    let generators: [UInt32] = [0x3b6a_57b2, 0x2650_8e6d, 0x1ea1_19fa, 0x3d42_33dd, 0x2a14_62b3]
    var checksum: UInt32 = 1
    for value in values {
      let top = checksum >> 25
      checksum = (checksum & 0x1ff_ffff) << 5 ^ UInt32(value)
      for (bit, generator) in generators.enumerated() where (top >> UInt32(bit)) & 1 == 1 {
        checksum ^= generator
      }
    }
    return checksum
  }

  private static func expand(_ hrp: [UInt8]) -> [UInt8] {
    hrp.map { $0 >> 5 } + [0] + hrp.map { $0 & 31 }
  }

  /// Encodes 8-bit `data` under the lowercase human-readable part `hrp`.
  package static func encode(hrp: String, data: [UInt8]) -> String {
    encode(hrp: hrp, values: convertBits(data, from: 8, to: 5, pad: true) ?? [])
  }

  /// Encodes 5-bit `values` as they are.
  package static func encode(hrp: String, values: [UInt8]) -> String {
    let hrpBytes = Array(hrp.utf8)
    let polymod = polymod(expand(hrpBytes) + values + [0, 0, 0, 0, 0, 0]) ^ 1
    let checksum = (0..<6).map { UInt8((polymod >> (5 * (5 - UInt32($0)))) & 31) }
    let encoded = hrpBytes + [UInt8(ascii: "1")] + (values + checksum).map { charset[Int($0)] }
    return String(validating: encoded, as: UTF8.self) ?? ""
  }

  /// Decodes a bech32 string into its lowercase human-readable part and 8-bit data; nil on any error (mixed case,
  /// bad characters, bad checksum, non-zero or overlong padding, too long).
  package static func decode(_ string: String) -> (hrp: String, data: [UInt8])? {
    guard let (hrp, values) = decodeValues(string), let data = convertBits(values, from: 5, to: 8, pad: false)
    else { return nil }
    return (hrp, data)
  }

  /// The same with the data as the 5-bit values it is written in, for a text whose fields are not whole bytes.
  package static func decodeValues(_ string: String) -> (hrp: String, values: [UInt8])? {
    let bytes = Array(string.utf8)
    guard bytes.count >= 8, bytes.count <= maxLength, bytes.allSatisfy({ (33...126).contains($0) }) else { return nil }
    let hasLower = bytes.contains { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) }
    let hasUpper = bytes.contains { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) }
    guard !(hasLower && hasUpper) else { return nil }
    let lower = bytes.map { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 + 32 : $0 }
    guard let separator = lower.lastIndex(of: UInt8(ascii: "1")), separator >= 1, separator + 7 <= lower.count else {
      return nil
    }
    let hrp = Array(lower[..<separator])
    var values: [UInt8] = []
    for byte in lower[(separator + 1)...] {
      guard let value = reverseCharset[byte] else { return nil }
      values.append(value)
    }
    guard polymod(expand(hrp) + values) == 1, let hrpString = String(validating: hrp, as: UTF8.self) else {
      return nil
    }
    return (hrpString, Array(values.dropLast(6)))
  }

  /// Regroups bits (BIP-173 `convertbits`). Without padding, leftover bits must be fewer than `from` and zero.
  package static func convertBits(_ data: [UInt8], from: Int, to: Int, pad: Bool) -> [UInt8]? {
    var accumulator = 0
    var bits = 0
    var output: [UInt8] = []
    let maxValue = (1 << to) - 1
    for value in data {
      guard Int(value) >> from == 0 else { return nil }
      accumulator = (accumulator << from) | Int(value)
      bits += from
      while bits >= to {
        bits -= to
        output.append(UInt8((accumulator >> bits) & maxValue))
      }
    }
    if pad {
      if bits > 0 { output.append(UInt8((accumulator << (to - bits)) & maxValue)) }
    } else if bits >= from || (accumulator << (to - bits)) & maxValue != 0 {
      return nil
    }
    return output
  }
}
