/// A message from a client to a relay (NIP-01, NIP-42, NIP-45, NIP-77).
public enum ClientMessage: Hashable, Sendable {
  case req(subscriptionID: String, filters: [Filter])
  case close(subscriptionID: String)
  /// Sends the event's `rawJSON` unchanged.
  case event(Event)
  case auth(Event)
  case count(subscriptionID: String, filters: [Filter])
  /// NIP-77: filter and the initial Negentropy message, lowercase hex.
  case negOpen(subscriptionID: String, filter: Filter, initialMessage: String)
  case negMsg(subscriptionID: String, message: String)
  case negClose(subscriptionID: String)

  /// The message type, the first array element.
  public var type: String {
    switch self {
    case .req: "REQ"
    case .close: "CLOSE"
    case .event: "EVENT"
    case .auth: "AUTH"
    case .count: "COUNT"
    case .negOpen: "NEG-OPEN"
    case .negMsg: "NEG-MSG"
    case .negClose: "NEG-CLOSE"
    }
  }

  /// Subscription ids are non-empty and at most 64 characters (NIP-01), counted as UTF-8 bytes: that is what a relay
  /// can measure, and a grapheme count would let one character of many scalars through.
  public static func isValidSubscriptionID(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.count <= 64
  }

  public func encoded() throws(NostrEncodingError) -> [UInt8] {
    var writer = JSONWriter()
    writer.raw("[")
    writer.string(type)
    switch self {
    case .req(let subscriptionID, let filters), .count(let subscriptionID, let filters):
      try Self.write(subscriptionID: subscriptionID, &writer)
      guard !filters.isEmpty else { throw .noFilters }
      for filter in filters {
        writer.raw(",")
        try filter.write(to: &writer)
      }
    case .close(let subscriptionID), .negClose(let subscriptionID):
      try Self.write(subscriptionID: subscriptionID, &writer)
    case .event(let event), .auth(let event):
      writer.raw(",")
      writer.raw(bytes: event.rawJSON)
    case .negOpen(let subscriptionID, let filter, let initialMessage):
      try Self.write(subscriptionID: subscriptionID, &writer)
      writer.raw(",")
      try filter.write(to: &writer)
      try Self.write(hexPayload: initialMessage, &writer)
    case .negMsg(let subscriptionID, let message):
      try Self.write(subscriptionID: subscriptionID, &writer)
      try Self.write(hexPayload: message, &writer)
    }
    writer.raw("]")
    return writer.bytes
  }

  private static func write(subscriptionID: String, _ writer: inout JSONWriter) throws(NostrEncodingError) {
    guard isValidSubscriptionID(subscriptionID) else { throw .invalidSubscriptionID(subscriptionID) }
    writer.raw(",")
    writer.string(subscriptionID)
  }

  private static func write(hexPayload: String, _ writer: inout JSONWriter) throws(NostrEncodingError) {
    guard Hex.decode(hexPayload) != nil else { throw .invalidHexPayload }
    writer.raw(",")
    writer.string(hexPayload)
  }

  /// Decodes a client message (the relay side of the codec, used by test relays).
  public init(json: some Sequence<UInt8>) throws(NostrDecodingError) {
    let bytes = Array(json)
    let (type, elements) = try MessageParts.split(try JSONParser.parse(bytes))
    guard let decode = Self.decoders[type] else { throw .unknownMessageType(type) }
    self = try decode(elements, bytes)
  }

  private typealias Decoder = @Sendable ([JSONNode], [UInt8]) throws(NostrDecodingError) -> ClientMessage

  private static let decoders: [String: Decoder] = [
    "REQ": { (elements, _) throws(NostrDecodingError) -> ClientMessage in
      .req(subscriptionID: try MessageParts.subscriptionID(elements), filters: try filters(elements))
    },
    "COUNT": { (elements, _) throws(NostrDecodingError) -> ClientMessage in
      .count(subscriptionID: try MessageParts.subscriptionID(elements), filters: try filters(elements))
    },
    "CLOSE": { (elements, _) throws(NostrDecodingError) -> ClientMessage in
      .close(subscriptionID: try MessageParts.subscriptionID(elements))
    },
    "EVENT": { (elements, bytes) throws(NostrDecodingError) -> ClientMessage in .event(try event(elements, bytes)) },
    "AUTH": { (elements, bytes) throws(NostrDecodingError) -> ClientMessage in .auth(try event(elements, bytes)) },
    "NEG-OPEN": { (elements, _) throws(NostrDecodingError) -> ClientMessage in
      let subscriptionID = try MessageParts.subscriptionID(elements)
      guard elements.count >= 3 else { throw .missingField("filter") }
      return .negOpen(
        subscriptionID: subscriptionID, filter: try Filter(node: elements[2]),
        initialMessage: try MessageParts.hexPayload(elements, 3))
    },
    "NEG-MSG": { (elements, _) throws(NostrDecodingError) -> ClientMessage in
      .negMsg(
        subscriptionID: try MessageParts.subscriptionID(elements), message: try MessageParts.hexPayload(elements, 2))
    },
    "NEG-CLOSE": { (elements, _) throws(NostrDecodingError) -> ClientMessage in
      .negClose(subscriptionID: try MessageParts.subscriptionID(elements))
    },
  ]

  private static func filters(_ elements: [JSONNode]) throws(NostrDecodingError) -> [Filter] {
    guard elements.count >= 3 else { throw .missingField("filter") }
    var filters: [Filter] = []
    for element in elements[2...] { filters.append(try Filter(node: element)) }
    return filters
  }

  private static func event(_ elements: [JSONNode], _ bytes: [UInt8]) throws(NostrDecodingError) -> Event {
    guard elements.count >= 2 else { throw .missingField("event") }
    return try Event(node: elements[1], source: bytes)
  }
}
