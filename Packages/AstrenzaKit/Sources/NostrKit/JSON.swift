/// A small strict JSON reader and writer for the Nostr wire format.
///
/// The reader keeps the byte range of every value, so an event decoded from a relay message keeps the exact bytes it
/// arrived in (plan 4.1: signatures verify on the exact bytes and re-broadcast is lossless). It is strict where
/// ambiguity could matter: duplicate object keys, unescaped control characters, lone surrogate escapes, invalid UTF-8
/// and trailing data are errors, and nesting is capped so hostile input cannot exhaust the stack.
struct JSONNode: Sendable {
  enum Value: Sendable {
    case null
    case bool(Bool)
    /// The number exactly as written (validated against the JSON number grammar).
    case number(String)
    case string(String)
    case array([JSONNode])
    case object([(key: String, value: JSONNode)])
  }

  let value: Value
  /// The bytes this value was read from, as offsets into the parsed buffer.
  let range: Range<Int>

  var stringValue: String? {
    if case .string(let string) = value { return string }
    return nil
  }

  var arrayValue: [JSONNode]? {
    if case .array(let array) = value { return array }
    return nil
  }

  var objectValue: [(key: String, value: JSONNode)]? {
    if case .object(let object) = value { return object }
    return nil
  }

  /// The value as an integer when it is written as one: no fraction, no exponent, within `Int64`.
  var int64Value: Int64? {
    if case .number(let text) = value, !text.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) {
      return Int64(text)
    }
    return nil
  }

  var typeName: String {
    switch value {
    case .null: "null"
    case .bool: "bool"
    case .number: "number"
    case .string: "string"
    case .array: "array"
    case .object: "object"
    }
  }
}

struct JSONParser {
  /// Deep enough for any Nostr message (a relay message nests an event's tags four levels deep).
  static let maxDepth = 64

  private let bytes: [UInt8]
  private var index = 0

  private init(bytes: [UInt8]) {
    self.bytes = bytes
  }

  /// Parses one complete JSON document; whitespace around it is allowed, anything else after it is not.
  static func parse(_ bytes: [UInt8]) throws(NostrDecodingError) -> JSONNode {
    var parser = JSONParser(bytes: bytes)
    parser.skipWhitespace()
    let node = try parser.parseValue(depth: 0)
    parser.skipWhitespace()
    guard parser.index == bytes.count else { throw parser.error("trailing data after the JSON value") }
    return node
  }

  private func error(_ reason: String) -> NostrDecodingError {
    .invalidJSON(offset: index, reason: reason)
  }

  private mutating func skipWhitespace() {
    while index < bytes.count {
      switch bytes[index] {
      case 0x20, 0x09, 0x0A, 0x0D: index += 1
      default: return
      }
    }
  }

  private mutating func parseValue(depth: Int) throws(NostrDecodingError) -> JSONNode {
    guard index < bytes.count else { throw error("unexpected end of input") }
    let start = index
    let value: JSONNode.Value
    switch bytes[index] {
    case UInt8(ascii: "{"): return try parseObject(depth: depth + 1)
    case UInt8(ascii: "["): return try parseArray(depth: depth + 1)
    case UInt8(ascii: "\""): value = .string(try parseString())
    case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): value = .number(try parseNumber())
    default: value = try parseLiteral()
    }
    return JSONNode(value: value, range: start..<index)
  }

  private mutating func parseLiteral() throws(NostrDecodingError) -> JSONNode.Value {
    for (literal, value) in [("true", JSONNode.Value.bool(true)), ("false", .bool(false)), ("null", .null)] {
      let utf8 = Array(literal.utf8)
      if index + utf8.count <= bytes.count, bytes[index..<(index + utf8.count)].elementsEqual(utf8) {
        index += utf8.count
        return value
      }
    }
    throw error("unexpected byte")
  }

  private mutating func parseArray(depth: Int) throws(NostrDecodingError) -> JSONNode {
    guard depth <= Self.maxDepth else { throw .nestingTooDeep }
    let start = index
    index += 1
    var elements: [JSONNode] = []
    skipWhitespace()
    if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
      index += 1
      return JSONNode(value: .array(elements), range: start..<index)
    }
    while true {
      skipWhitespace()
      elements.append(try parseValue(depth: depth))
      skipWhitespace()
      guard index < bytes.count else { throw error("unexpected end of input") }
      switch bytes[index] {
      case UInt8(ascii: ","):
        index += 1
      case UInt8(ascii: "]"):
        index += 1
        return JSONNode(value: .array(elements), range: start..<index)
      default:
        throw error("expected , or ]")
      }
    }
  }

  private mutating func parseObject(depth: Int) throws(NostrDecodingError) -> JSONNode {
    guard depth <= Self.maxDepth else { throw .nestingTooDeep }
    let start = index
    index += 1
    var members: [(key: String, value: JSONNode)] = []
    var keys: Set<[UInt8]> = []
    skipWhitespace()
    if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
      index += 1
      return JSONNode(value: .object(members), range: start..<index)
    }
    while true {
      skipWhitespace()
      guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw error("expected an object key") }
      let key = try parseString()
      // Keys compare by their bytes, not by Swift's canonical string equivalence.
      guard keys.insert(Array(key.utf8)).inserted else { throw .duplicateKey(key) }
      skipWhitespace()
      guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw error("expected :") }
      index += 1
      skipWhitespace()
      members.append((key, try parseValue(depth: depth)))
      skipWhitespace()
      guard index < bytes.count else { throw error("unexpected end of input") }
      switch bytes[index] {
      case UInt8(ascii: ","):
        index += 1
      case UInt8(ascii: "}"):
        index += 1
        return JSONNode(value: .object(members), range: start..<index)
      default:
        throw error("expected , or }")
      }
    }
  }

  private mutating func parseNumber() throws(NostrDecodingError) -> String {
    let start = index
    skip(UInt8(ascii: "-"))
    if !skip(UInt8(ascii: "0")) { try digits() }
    if skip(UInt8(ascii: ".")) { try digits() }
    if skip(UInt8(ascii: "e")) || skip(UInt8(ascii: "E")) {
      if !skip(UInt8(ascii: "+")) { skip(UInt8(ascii: "-")) }
      try digits()
    }
    return String(validating: bytes[start..<index], as: UTF8.self) ?? ""
  }

  /// Consumes `byte` when it is next.
  @discardableResult
  private mutating func skip(_ byte: UInt8) -> Bool {
    guard index < bytes.count, bytes[index] == byte else { return false }
    index += 1
    return true
  }

  /// Consumes one or more digits.
  private mutating func digits() throws(NostrDecodingError) {
    guard index < bytes.count, isDigit(bytes[index]) else { throw error("invalid number") }
    while index < bytes.count, isDigit(bytes[index]) { index += 1 }
  }

  private func isDigit(_ byte: UInt8) -> Bool {
    byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
  }

  private mutating func parseString() throws(NostrDecodingError) -> String {
    index += 1  // opening quote
    var buffer: [UInt8] = []
    while true {
      guard index < bytes.count else { throw error("unterminated string") }
      let byte = bytes[index]
      switch byte {
      case UInt8(ascii: "\""):
        index += 1
        guard let string = String(validating: buffer, as: UTF8.self) else { throw error("invalid UTF-8 in string") }
        return string
      case UInt8(ascii: "\\"):
        index += 1
        try parseEscape(into: &buffer)
      case 0x00..<0x20:
        throw error("unescaped control character in string")
      default:
        buffer.append(byte)
        index += 1
      }
    }
  }

  /// The single-character escapes of JSON and the bytes they stand for.
  private static let simpleEscapes: [UInt8: UInt8] = [
    UInt8(ascii: "\""): 0x22, UInt8(ascii: "\\"): 0x5C, UInt8(ascii: "/"): 0x2F, UInt8(ascii: "b"): 0x08,
    UInt8(ascii: "f"): 0x0C, UInt8(ascii: "n"): 0x0A, UInt8(ascii: "r"): 0x0D, UInt8(ascii: "t"): 0x09,
  ]

  private mutating func parseEscape(into buffer: inout [UInt8]) throws(NostrDecodingError) {
    guard index < bytes.count else { throw error("unterminated escape") }
    let byte = bytes[index]
    index += 1
    if let unescaped = Self.simpleEscapes[byte] {
      buffer.append(unescaped)
    } else if byte == UInt8(ascii: "u") {
      let scalar = try parseUnicodeEscape()
      buffer.append(contentsOf: Array(String(Character(scalar)).utf8))
    } else {
      throw error("invalid escape")
    }
  }

  /// The scalar of a `\uXXXX` escape (after the `u`), joining a surrogate pair; a lone surrogate is an error.
  private mutating func parseUnicodeEscape() throws(NostrDecodingError) -> Unicode.Scalar {
    var scalarValue = try parseHex4()
    if (0xD800...0xDBFF).contains(scalarValue) {
      guard index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u")
      else { throw error("lone surrogate escape") }
      index += 2
      let low = try parseHex4()
      guard (0xDC00...0xDFFF).contains(low) else { throw error("lone surrogate escape") }
      scalarValue = 0x10000 + ((scalarValue - 0xD800) << 10) + (low - 0xDC00)
    }
    // Unicode.Scalar refuses the remaining case, a lone low surrogate.
    guard let scalar = Unicode.Scalar(scalarValue) else { throw error("lone surrogate escape") }
    return scalar
  }

  private mutating func parseHex4() throws(NostrDecodingError) -> UInt32 {
    guard index + 4 <= bytes.count else { throw error("truncated unicode escape") }
    var value: UInt32 = 0
    for _ in 0..<4 {
      guard let nibble = Hex.nibble(bytes[index]) ?? Hex.upperNibble(bytes[index]) else {
        throw error("invalid unicode escape")
      }
      value = value << 4 | UInt32(nibble)
      index += 1
    }
    return value
  }
}

/// Writes JSON for the wire. Strings escape `"`, `\` and every control character (so the output is valid JSON);
/// everything else is written verbatim as UTF-8. This is not the NIP-01 id serialization: see
/// `Event.canonicalSerialization`.
struct JSONWriter {
  private(set) var bytes: [UInt8] = []

  mutating func raw(_ text: StaticString) {
    text.withUTF8Buffer { bytes.append(contentsOf: $0) }
  }

  mutating func raw(bytes other: some Sequence<UInt8>) {
    bytes.append(contentsOf: other)
  }

  mutating func integer(_ value: some BinaryInteger) {
    bytes.append(contentsOf: Array(String(value).utf8))
  }

  mutating func bool(_ value: Bool) {
    raw(value ? "true" : "false")
  }

  mutating func string(_ string: String) {
    bytes.append(UInt8(ascii: "\""))
    for byte in string.utf8 {
      switch byte {
      case 0x22: raw("\\\"")
      case 0x5C: raw("\\\\")
      case 0x0A: raw("\\n")
      case 0x0D: raw("\\r")
      case 0x09: raw("\\t")
      case 0x08: raw("\\b")
      case 0x0C: raw("\\f")
      case 0x00..<0x20:
        raw("\\u00")
        bytes.append(Hex.digits[Int(byte >> 4)])
        bytes.append(Hex.digits[Int(byte & 0x0F)])
      default:
        bytes.append(byte)
      }
    }
    bytes.append(UInt8(ascii: "\""))
  }

  mutating func stringArray(_ strings: [String]) {
    bytes.append(UInt8(ascii: "["))
    for (offset, string) in strings.enumerated() {
      if offset > 0 { bytes.append(UInt8(ascii: ",")) }
      self.string(string)
    }
    bytes.append(UInt8(ascii: "]"))
  }
}
