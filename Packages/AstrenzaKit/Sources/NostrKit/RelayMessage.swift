/// A message from a relay to a client (NIP-01, NIP-42, NIP-45, NIP-67, NIP-77).
///
/// Decoding tolerates extra trailing elements (NIP-67 relies on that) and rejects missing or mistyped required ones;
/// advisory elements (EOSE hints, reason params) that do not read are dropped, and a missing OK or CLOSED message
/// reads as empty. A message type this codec does not know throws `NostrDecodingError.unknownMessageType` so the
/// caller can log it.
public enum RelayMessage: Hashable, Sendable {
  case event(subscriptionID: String, event: Event)
  case ok(eventID: EventID, accepted: Bool, reason: RelayReason)
  /// `hints` is nil when the relay sent no NIP-67 array, and may be empty when it sent an empty array or only
  /// non-string hints.
  case eose(subscriptionID: String, hints: [EOSEHint]?)
  case closed(subscriptionID: String, reason: RelayReason)
  case notice(String)
  case auth(challenge: String)
  case count(subscriptionID: String, result: CountResult)
  case negMsg(subscriptionID: String, message: String)
  case negErr(subscriptionID: String, reason: RelayReason)

  /// The message type, the first array element.
  public var type: String {
    switch self {
    case .event: "EVENT"
    case .ok: "OK"
    case .eose: "EOSE"
    case .closed: "CLOSED"
    case .notice: "NOTICE"
    case .auth: "AUTH"
    case .count: "COUNT"
    case .negMsg: "NEG-MSG"
    case .negErr: "NEG-ERR"
    }
  }

  public init(json: some Sequence<UInt8>) throws(NostrDecodingError) {
    let bytes = Array(json)
    let (type, elements) = try MessageParts.split(try JSONParser.parse(bytes))
    guard let decode = Self.decoders[type] else { throw .unknownMessageType(type) }
    self = try decode(elements, bytes)
  }

  private typealias Decoder = @Sendable ([JSONNode], [UInt8]) throws(NostrDecodingError) -> RelayMessage

  private static let decoders: [String: Decoder] = [
    "EVENT": { (elements, bytes) throws(NostrDecodingError) -> RelayMessage in
      let subscriptionID = try MessageParts.subscriptionID(elements)
      guard elements.count >= 3 else { throw .missingField("event") }
      return .event(subscriptionID: subscriptionID, event: try Event(node: elements[2], source: bytes))
    },
    "OK": { (elements, _) throws(NostrDecodingError) -> RelayMessage in try decodeOK(elements) },
    "EOSE": { (elements, _) throws(NostrDecodingError) -> RelayMessage in
      .eose(subscriptionID: try MessageParts.subscriptionID(elements), hints: hints(elements))
    },
    "CLOSED": { (elements, _) throws(NostrDecodingError) -> RelayMessage in
      // Like OK: a relay that leaves out the message is read as an empty message.
      .closed(
        subscriptionID: try MessageParts.subscriptionID(elements),
        reason: elements.count >= 3 ? try MessageParts.reason(elements, 2) : RelayReason(""))
    },
    "NOTICE": { (elements, _) throws(NostrDecodingError) -> RelayMessage in
      .notice(try MessageParts.string(elements, 1, "message"))
    },
    "AUTH": { (elements, _) throws(NostrDecodingError) -> RelayMessage in
      .auth(challenge: try MessageParts.string(elements, 1, "challenge"))
    },
    "COUNT": { (elements, _) throws(NostrDecodingError) -> RelayMessage in
      .count(subscriptionID: try MessageParts.subscriptionID(elements), result: try countResult(elements))
    },
    "NEG-MSG": { (elements, _) throws(NostrDecodingError) -> RelayMessage in
      .negMsg(
        subscriptionID: try MessageParts.subscriptionID(elements), message: try MessageParts.hexPayload(elements, 2))
    },
    "NEG-ERR": { (elements, _) throws(NostrDecodingError) -> RelayMessage in
      .negErr(subscriptionID: try MessageParts.subscriptionID(elements), reason: try MessageParts.reason(elements, 2))
    },
  ]

  private static func decodeOK(_ elements: [JSONNode]) throws(NostrDecodingError) -> RelayMessage {
    guard let eventID = EventID(hex: try MessageParts.string(elements, 1, "event id")) else {
      throw .invalidField("event id")
    }
    guard elements.count >= 3, case .bool(let accepted) = elements[2].value else { throw .invalidField("accepted") }
    // NIP-01 says the message is always present; an old relay that omits it is read as an empty message.
    let reason = elements.count >= 4 ? try MessageParts.reason(elements, 3) : RelayReason("")
    return .ok(eventID: eventID, accepted: accepted, reason: reason)
  }

  /// NIP-67 hints are advisory: a third element that is not an array reads as no hints, and a hint that is not a
  /// string is skipped, so a malformed hint never costs the client the EOSE itself.
  private static func hints(_ elements: [JSONNode]) -> [EOSEHint]? {
    guard elements.count >= 3, let array = elements[2].arrayValue else { return nil }
    return array.compactMap { $0.stringValue.map(EOSEHint.init) }
  }

  private static func countResult(_ elements: [JSONNode]) throws(NostrDecodingError) -> CountResult {
    guard elements.count >= 3, let members = elements[2].objectValue else { throw .invalidField("count") }
    var count: Int?
    var result = CountResult(count: 0)
    for (key, value) in members {
      switch (key, value.value) {
      case ("count", _):
        guard let number = value.int64Value, number >= 0, let int = Int(exactly: number) else {
          throw .invalidField("count")
        }
        count = int
      case ("approximate", .bool(let bool)): result.isApproximate = bool
      case ("hll", .string(let string)): result.hll = string
      case ("approximate", _), ("hll", _): throw .invalidField(key)
      default: continue
      }
    }
    guard let count else { throw .missingField("count") }
    result.count = count
    return result
  }

  /// Encodes the message as a relay would send it (used by test relays). Events are sent as their `rawJSON`.
  public func encoded() -> [UInt8] {
    var writer = JSONWriter()
    writer.raw("[")
    writer.string(type)
    switch self {
    case .event(let subscriptionID, let event):
      writer.strings([subscriptionID])
      writer.raw(",")
      writer.raw(bytes: event.rawJSON)
    case .ok(let eventID, let accepted, let reason):
      writer.strings([eventID.hex])
      writer.raw(accepted ? ",true" : ",false")
      writer.reason(reason)
    case .eose(let subscriptionID, let hints):
      writer.strings([subscriptionID])
      if let hints {
        writer.raw(",")
        writer.stringArray(hints.map(\.wireValue))
      }
    case .closed(let subscriptionID, let reason), .negErr(let subscriptionID, let reason):
      writer.strings([subscriptionID])
      writer.reason(reason)
    case .notice(let string), .auth(let string):
      writer.strings([string])
    case .count(let subscriptionID, let result):
      writer.strings([subscriptionID])
      writer.count(result)
    case .negMsg(let subscriptionID, let message):
      writer.strings([subscriptionID, message])
    }
    writer.raw("]")
    return writer.bytes
  }
}

extension JSONWriter {
  /// Writes `,"a","b"...`.
  fileprivate mutating func strings(_ strings: [String]) {
    for string in strings {
      raw(",")
      self.string(string)
    }
  }

  fileprivate mutating func reason(_ reason: RelayReason) {
    strings([reason.raw])
    if let params = reason.params { strings([params]) }
  }

  fileprivate mutating func count(_ result: CountResult) {
    raw(",{\"count\":")
    integer(result.count)
    if result.isApproximate { raw(",\"approximate\":true") }
    if let hll = result.hll {
      raw(",\"hll\":")
      string(hll)
    }
    raw("}")
  }
}
