/// A reason string from `OK`, `CLOSED` or `NEG-ERR`, split into its machine-readable prefix and the human-readable
/// rest (NIP-01, NIP-42, NIP-77), plus the optional params element that follows it.
public struct RelayReason: Hashable, Sendable {
  public enum Prefix: Hashable, Sendable {
    case duplicate
    case pow
    case blocked
    case rateLimited
    case invalid
    case restricted
    case mute
    case error
    /// NIP-42.
    case authRequired
    /// Used by relays for filters they cannot serve (NIP-01 example).
    case unsupported
    /// NIP-77 `NEG-ERR` for a timed-out query.
    case closed
    /// A single-word prefix this codec does not know.
    case other(String)

    private static let known: [String: Prefix] = [
      "duplicate": .duplicate, "pow": .pow, "blocked": .blocked, "rate-limited": .rateLimited, "invalid": .invalid,
      "restricted": .restricted, "mute": .mute, "error": .error, "auth-required": .authRequired,
      "unsupported": .unsupported, "closed": .closed,
      // No word of NIP-01, but what a common relay plugin says.
      "rate-limit": .rateLimited,
    ]

    init(word: String) {
      self = Self.known[word] ?? .other(word)
    }
  }

  /// The reason exactly as received.
  public let raw: String
  /// The machine-readable prefix, or nil when the reason has none (no colon, or more than one word before it).
  public let prefix: Prefix?
  /// The human-readable part: after the prefix and its colon (one leading space removed), or all of `raw`.
  public let message: String
  /// The optional element after the reason (`OK` 5th, `CLOSED` 4th, `NEG-ERR` 4th), as a string.
  public let params: String?

  public init(_ raw: String, params: String? = nil) {
    self.raw = raw
    self.params = params
    // Scalars, not characters: a message starting with a combining mark would join the colon or space into one
    // character.
    let scalars = raw.unicodeScalars
    if let colon = scalars.firstIndex(of: ":"), case let word = String(scalars[..<colon]), Self.isPrefixWord(word) {
      prefix = Prefix(word: word)
      var rest = scalars[scalars.index(after: colon)...]
      if rest.first == " " { rest = rest.dropFirst() }
      message = String(rest)
    } else {
      prefix = nil
      message = raw
    }
  }

  /// A machine-readable prefix is one lowercase word: letters, digits, `-` and `_`.
  private static func isPrefixWord(_ word: String) -> Bool {
    !word.isEmpty
      && word.utf8.allSatisfy { byte in
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
          || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
      }
  }

  /// For a `rate-limited` reason, the back-off its params give: a zero-free decimal string of a positive number of
  /// milliseconds (NIP-01). Nil when absent or malformed, which never means "retry now".
  public var retryAfterMilliseconds: Int? {
    guard prefix == .rateLimited, let params, let first = params.utf8.first, first != UInt8(ascii: "0"),
      params.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
      let value = Int(params), value > 0
    else { return nil }
    return value
  }
}

/// A NIP-67 `EOSE` hint.
public enum EOSEHint: Hashable, Sendable {
  /// Every stored matching event was sent.
  case finish
  /// The relay holds more matching stored events.
  case more
  /// More stored events may be available after AUTH.
  case auth
  /// A hint this codec does not know; NIP-67 says to treat it as absent.
  case unknown(String)

  init(_ string: String) {
    switch string {
    case "finish": self = .finish
    case "more": self = .more
    case "auth": self = .auth
    default: self = .unknown(string)
    }
  }

  var wireValue: String {
    switch self {
    case .finish: "finish"
    case .more: "more"
    case .auth: "auth"
    case .unknown(let string): string
    }
  }
}

/// The result of a NIP-45 `COUNT`.
public struct CountResult: Hashable, Sendable {
  public var count: Int
  /// True when the relay said the count is probabilistic; absent means false.
  public var isApproximate: Bool
  /// HyperLogLog registers, hex as received.
  public var hll: String?

  public init(count: Int, isApproximate: Bool = false, hll: String? = nil) {
    self.count = count
    self.isApproximate = isApproximate
    self.hll = hll
  }
}

/// Shared helpers for reading message arrays.
enum MessageParts {
  static func split(_ node: JSONNode) throws(NostrDecodingError) -> (String, [JSONNode]) {
    guard let elements = node.arrayValue, let type = elements.first?.stringValue else { throw .notAMessage }
    return (type, elements)
  }

  static func string(_ elements: [JSONNode], _ index: Int, _ name: String) throws(NostrDecodingError) -> String {
    guard index < elements.count else { throw .missingField(name) }
    guard let string = elements[index].stringValue else { throw .invalidField(name) }
    return string
  }

  static func subscriptionID(_ elements: [JSONNode]) throws(NostrDecodingError) -> String {
    try string(elements, 1, "subscription id")
  }

  static func hexPayload(_ elements: [JSONNode], _ index: Int) throws(NostrDecodingError) -> String {
    let string = try string(elements, index, "negentropy message")
    guard Hex.decode(string) != nil else { throw .invalidField("negentropy message") }
    return string
  }

  /// A reason string at `index` and the optional params element after it: a string, or a number kept as written
  /// (some relays send the NEG-ERR limit as one). Params are advisory, so any other value reads as no params rather
  /// than failing the whole message.
  static func reason(_ elements: [JSONNode], _ index: Int) throws(NostrDecodingError) -> RelayReason {
    let message = try string(elements, index, "reason")
    guard index + 1 < elements.count else { return RelayReason(message) }
    switch elements[index + 1].value {
    case .string(let string): return RelayReason(message, params: string)
    case .number(let text): return RelayReason(message, params: text)
    default: return RelayReason(message)
    }
  }
}
