import NostrKit

/// A Lightning invoice (BOLT-11), read as far as a zap needs it: what it asks for, of which network, for how long, and
/// what it was made for. Its signature is the wallet's to check, which pays it.
public struct Bolt11: Hashable, Sendable {
  public enum Refusal: Error, Hashable, Sendable {
    /// No invoice, or one that says something twice.
    case unreadable
    /// One of a test network.
    case otherNetwork
  }

  /// The invoice, in lower case.
  public let text: String
  /// In millisatoshis; nil when whoever pays chooses.
  public let amount: Int64?
  public let createdAt: Int64
  /// Unix seconds; an hour after it was made when it names no time.
  public let expiresAt: Int64
  /// What the payment is known by, everywhere: 32 bytes in hex.
  public let paymentHash: String
  /// The hash of what it was made for: 32 bytes in hex.
  public let descriptionHash: String?

  public init(_ text: String) throws(Refusal) {
    guard let (prefix, values) = Bech32.decodeValues(text), prefix.hasPrefix("ln") else { throw .unreadable }
    amount = try Self.amount(prefix)
    guard values.count >= Self.timeLength + Self.signatureLength else { throw .unreadable }
    let fields = try Self.fields(values[Self.timeLength..<(values.count - Self.signatureLength)])
    guard let paymentHash = fields[Self.paymentField].flatMap(Self.hash) else { throw .unreadable }
    createdAt = Self.number(values[..<Self.timeLength])
    let length = fields[Self.expiryField].map(Self.number) ?? Self.defaultExpiry
    expiresAt = createdAt.addingReportingOverflow(length).overflow ? .max : createdAt + length
    self.paymentHash = paymentHash
    descriptionHash = fields[Self.descriptionHashField].flatMap(Self.hash)
    self.text = text.lowercased()
  }

  // MARK: - The parts

  private static let timeLength = 7
  private static let signatureLength = 104
  /// 256 bits in values of five.
  private static let hashLength = 52
  private static let defaultExpiry: Int64 = 3_600
  /// The letters `p`, `d`, `h` and `x`, as the values bech32 writes them for.
  private static let paymentField: UInt8 = 1
  private static let descriptionField: UInt8 = 13
  private static let descriptionHashField: UInt8 = 23
  private static let expiryField: UInt8 = 6

  /// Of `lnbc2500u`: `lnbc` for the main network, then the number and its unit.
  private static func amount(_ prefix: String) throws(Refusal) -> Int64? {
    guard prefix.hasPrefix("lnbc") else { throw .otherNetwork }
    let text = prefix.dropFirst(4)
    guard !text.isEmpty else { return nil }
    let digits = text.prefix { ("0"..."9").contains($0) }
    // `lnbcrt` is a test network: its letters stand where the number would.
    guard !digits.isEmpty else { throw .otherNetwork }
    guard !digits.hasPrefix("0"), let number = Int64(digits) else { throw .unreadable }
    let unit = text.dropFirst(digits.count)
    // `p` counts tenths of a millisatoshi.
    if unit == "p" {
      guard number.isMultiple(of: 10) else { throw .unreadable }
      return number / 10
    }
    guard let factor = units[String(unit)] else { throw .unreadable }
    let (amount, overflow) = number.multipliedReportingOverflow(by: factor)
    guard !overflow else { throw .unreadable }
    return amount
  }

  /// In millisatoshis; without a letter it is whole bitcoins.
  private static let units: [String: Int64] = ["": 100_000_000_000, "m": 100_000_000, "u": 100_000, "n": 100]

  /// The fields a zap needs, by their letter; the rest is the wallet's. As BOLT-11 says, a hash of another length makes
  /// the invoice unreadable, and so does saying twice what it is for, in two ways or in one: a wallet might go by the
  /// other.
  private static func fields(_ values: ArraySlice<UInt8>) throws(Refusal) -> [UInt8: ArraySlice<UInt8>] {
    var fields: [UInt8: ArraySlice<UInt8>] = [:]
    var rest = values
    while !rest.isEmpty {
      guard rest.count >= 3 else { throw .unreadable }
      let letter = rest[rest.startIndex]
      let length = Int(number(rest.dropFirst().prefix(2)))
      rest = rest.dropFirst(3)
      guard rest.count >= length else { throw .unreadable }
      let field = rest.prefix(length)
      rest = rest.dropFirst(length)
      switch letter {
      case paymentField, descriptionHashField:
        guard length == hashLength else { throw .unreadable }
      case expiryField, descriptionField: break
      default: continue
      }
      guard fields.updateValue(field, forKey: letter) == nil else { throw .unreadable }
    }
    guard fields[descriptionField] == nil || fields[descriptionHashField] == nil else { throw .unreadable }
    return fields
  }

  /// Big-endian; one too large is the largest.
  private static func number(_ values: ArraySlice<UInt8>) -> Int64 {
    var number: Int64 = 0
    for value in values {
      guard number <= Int64.max >> 5 else { return .max }
      number = number << 5 | Int64(value)
    }
    return number
  }

  private static func hash(_ values: ArraySlice<UInt8>) -> String? {
    guard let bytes = Bech32.convertBits(Array(values), from: 5, to: 8, pad: false), bytes.count == 32 else {
      return nil
    }
    return Hex.encode(bytes)
  }
}
