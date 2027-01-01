/// The parts of a NIP-11 relay information document that the client uses: the `limitation` object, whether it names
/// fees, the supported NIPs, and the push server beside the relay. Relays write these documents freely, so reading is
/// lenient: a field of the wrong type, a fraction or a negative number reads as absent rather than failing the document.
/// Only bytes that are not a JSON object fail.
public struct RelayInformationDocument: Hashable, Codable, Sendable {
  public var maxSubscriptions: Int?
  public var maxFilters: Int?
  public var maxLimit: Int?
  public var maxMessageLength: Int?
  /// Absent reads as false.
  public var authRequired = false
  public var paymentRequired = false
  public var restrictedWrites = false
  public var supportedNIPs: [Int]
  /// Those with a letter in their name, as they are written (`9a`). Nil when there is none, also in a document that was
  /// kept before they were read.
  public var letteredNIPs: [String]?
  /// The push server the relay says is beside it, as it wrote the address (NIP-WP). Only that server's own word makes it
  /// true.
  public var pushGateway: String?

  /// Longer than any host's address may be.
  private static let addressLength = 300

  public init(
    maxSubscriptions: Int? = nil, maxFilters: Int? = nil, maxLimit: Int? = nil, maxMessageLength: Int? = nil,
    authRequired: Bool = false, paymentRequired: Bool = false, restrictedWrites: Bool = false,
    supportedNIPs: [Int] = [], letteredNIPs: [String]? = nil, pushGateway: String? = nil
  ) {
    self.maxSubscriptions = maxSubscriptions
    self.maxFilters = maxFilters
    self.maxLimit = maxLimit
    self.maxMessageLength = maxMessageLength
    self.authRequired = authRequired
    self.paymentRequired = paymentRequired
    self.restrictedWrites = restrictedWrites
    self.supportedNIPs = supportedNIPs
    self.letteredNIPs = letteredNIPs
    self.pushGateway = pushGateway
  }

  /// Reads the document (the body of a GET with `Accept: application/nostr+json`).
  public init(json: some Sequence<UInt8>) throws(NostrDecodingError) {
    let root = try JSONParser.parse(Array(json))
    guard let members = root.objectValue else { throw .invalidField("relay information: expected an object") }
    self.init()
    for (key, value) in members {
      switch key {
      case "limitation": readLimitation(value)
      // Some name their prices and forget the limitation.
      case "fees" where (value.objectValue ?? []).contains(where: { $0.value.arrayValue?.isEmpty == false }):
        paymentRequired = true
      case "supported_nips":
        supportedNIPs = (value.arrayValue ?? []).compactMap { $0.int64Value.flatMap { Int(exactly: $0) } }
        let lettered = Set((value.arrayValue ?? []).compactMap(\.stringValue).filter(Self.isLettered))
        letteredNIPs = lettered.isEmpty ? nil : lettered.sorted()
      case "push_gateway":
        pushGateway = value.stringValue.flatMap { $0.utf8.count <= Self.addressLength ? $0 : nil }
      default: break
      }
    }
  }

  private mutating func readLimitation(_ node: JSONNode) {
    for (key, value) in node.objectValue ?? [] {
      switch key {
      case "max_subscriptions": maxSubscriptions = Self.count(value)
      case "max_filters": maxFilters = Self.count(value)
      case "max_limit": maxLimit = Self.count(value)
      case "max_message_length": maxMessageLength = Self.count(value)
      case "auth_required": authRequired = Self.flag(value)
      case "payment_required": paymentRequired = paymentRequired || Self.flag(value)
      case "restricted_writes": restrictedWrites = Self.flag(value)
      default: break
      }
    }
  }

  /// Two characters, as the names of all NIPs are, so a stranger's list stays short.
  private static func isLettered(_ name: String) -> Bool {
    name.utf8.count == 2 && name.utf8.allSatisfy { Hex.nibble($0) != nil } && Int(name) == nil
  }

  /// A whole, non-negative number that fits `Int`; anything else is absent.
  private static func count(_ node: JSONNode) -> Int? {
    guard let value = node.int64Value, value >= 0 else { return nil }
    return Int(exactly: value)
  }

  /// `true` only when written as `true`.
  private static func flag(_ node: JSONNode) -> Bool {
    if case .bool(let value) = node.value { return value }
    return false
  }
}
