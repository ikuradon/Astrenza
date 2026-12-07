/// One tag of an event: an array of strings whose first element is the tag name (NIP-01).
public struct Tag: Hashable, Sendable, ExpressibleByArrayLiteral {
  public var fields: [String]

  public init(_ fields: [String]) {
    self.fields = fields
  }

  public init(arrayLiteral elements: String...) {
    fields = elements
  }

  /// The first element, the tag name (`e`, `p`, `imeta`, ...).
  public var name: String? { fields.first }

  /// The second element, the tag value (the only element relays index).
  public var value: String? { self[1] }

  /// The element at `index`, or nil when the tag is shorter.
  public subscript(index: Int) -> String? {
    fields.indices.contains(index) ? fields[index] : nil
  }
}

/// A Nostr event as received, with the exact JSON bytes it was decoded from.
///
/// Decoding checks the shape of every field (lowercase hex of the right length for `id`, `pubkey` and `sig`, a kind
/// within 0-65535, tags as arrays of strings) but not the id or the signature: `NostrCrypto` verifies those. Fields
/// this type does not know stay in `rawJSON`, so re-broadcasting an event sends exactly what was received.
public struct Event: Hashable, Sendable {
  public let id: EventID
  public let pubkey: PublicKey
  public let createdAt: Int64
  public let kind: Int
  public let tags: [Tag]
  public let content: String
  public let sig: Signature
  /// The JSON object exactly as it was received (or written by `init(id:pubkey:createdAt:kind:tags:content:sig:)`).
  public let rawJSON: [UInt8]

  public static let kindRange = 0...65_535

  /// Builds an event from its fields and writes its JSON. Nothing is checked: `NostrCrypto` verifies id and signature.
  public init(
    id: EventID, pubkey: PublicKey, createdAt: Int64, kind: Int, tags: [Tag], content: String, sig: Signature
  ) {
    self.id = id
    self.pubkey = pubkey
    self.createdAt = createdAt
    self.kind = kind
    self.tags = tags
    self.content = content
    self.sig = sig
    var writer = JSONWriter()
    writer.raw("{\"id\":")
    writer.string(id.hex)
    writer.raw(",\"pubkey\":")
    writer.string(pubkey.hex)
    writer.raw(",\"created_at\":")
    writer.integer(createdAt)
    writer.raw(",\"kind\":")
    writer.integer(kind)
    writer.raw(",\"tags\":[")
    for (offset, tag) in tags.enumerated() {
      if offset > 0 { writer.raw(",") }
      writer.stringArray(tag.fields)
    }
    writer.raw("],\"content\":")
    writer.string(content)
    writer.raw(",\"sig\":")
    writer.string(sig.hex)
    writer.raw("}")
    rawJSON = writer.bytes
  }

  /// Decodes one event JSON object.
  public init(json: some Sequence<UInt8>) throws(NostrDecodingError) {
    let bytes = Array(json)
    let node = try JSONParser.parse(bytes)
    try self.init(node: node, source: bytes)
  }

  public init(json: String) throws(NostrDecodingError) {
    try self.init(json: Array(json.utf8))
  }

  init(node: JSONNode, source: [UInt8]) throws(NostrDecodingError) {
    guard let members = node.objectValue else { throw .invalidField("event: expected an object") }
    // Keys are unique (the parser refuses duplicates); fields this type does not know stay in rawJSON.
    var fields: [String: JSONNode] = [:]
    for (key, value) in members { fields[key] = value }
    func field(_ name: String) throws(NostrDecodingError) -> JSONNode {
      guard let node = fields[name] else { throw .missingField(name) }
      return node
    }
    id = try Self.hexField(try field("id"), "id", EventID.init(hex:))
    pubkey = try Self.hexField(try field("pubkey"), "pubkey", PublicKey.init(hex:))
    guard let createdAt = try field("created_at").int64Value else { throw .invalidField("created_at") }
    self.createdAt = createdAt
    guard let kind = try field("kind").int64Value, Self.kindRange.contains(Int(clamping: kind)) else {
      throw .invalidField("kind")
    }
    self.kind = Int(kind)
    tags = try Self.decodeTags(try field("tags"))
    guard let content = try field("content").stringValue else { throw .invalidField("content") }
    self.content = content
    sig = try Self.hexField(try field("sig"), "sig", Signature.init(hex:))
    rawJSON = Array(source[node.range])
  }

  private static func hexField<T>(
    _ node: JSONNode, _ key: String, _ make: (String) -> T?
  ) throws(NostrDecodingError) -> T {
    guard let string = node.stringValue, let value = make(string) else { throw .invalidField(key) }
    return value
  }

  private static func decodeTags(_ node: JSONNode) throws(NostrDecodingError) -> [Tag] {
    guard let array = node.arrayValue else { throw .invalidField("tags") }
    var tags: [Tag] = []
    tags.reserveCapacity(array.count)
    for element in array {
      guard let fields = element.arrayValue else { throw .invalidField("tags: a tag is not an array") }
      var strings: [String] = []
      strings.reserveCapacity(fields.count)
      for field in fields {
        guard let string = field.stringValue else { throw .invalidField("tags: a tag element is not a string") }
        strings.append(string)
      }
      tags.append(Tag(strings))
    }
    return tags
  }

  /// The raw JSON as a string.
  public var rawJSONString: String { String(validating: rawJSON, as: UTF8.self) ?? "" }

  /// The tags named `name`, in order.
  public func tags(named name: String) -> [Tag] {
    tags.filter { $0.name == name }
  }

  /// The bytes whose SHA-256 is the event id (NIP-01), for this event's fields.
  public var canonicalSerialization: [UInt8] {
    Self.canonicalSerialization(pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
  }

  /// The NIP-01 serialization `[0,<pubkey>,<created_at>,<kind>,<tags>,<content>]` with exactly the escapes NIP-01
  /// lists: line feed, double quote, backslash, carriage return, tab, backspace and form feed. Every other character
  /// is written verbatim as UTF-8, including the other control characters (a generic JSON encoder writes those as
  /// `\u00XX`, which would give a different id; see `jsonStringifySerialization`). The same rule applies to tag
  /// strings. This is the only form used to build ids.
  public static func canonicalSerialization(
    pubkey: PublicKey, createdAt: Int64, kind: Int, tags: [Tag], content: String
  ) -> [UInt8] {
    SerializationWriter(escapesUnlistedControlCharacters: false).serialize(
      pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
  }
}

extension Event {
  /// NIP-01 kind classes.
  public enum KindClass: Hashable, Sendable {
    case regular
    case replaceable
    case ephemeral
    case addressable
    /// Kinds NIP-01 leaves undefined (for example 45-999).
    case unclassified
  }

  public var kindClass: KindClass { Self.kindClass(of: kind) }

  public static func kindClass(of kind: Int) -> KindClass {
    switch kind {
    case 1, 2, 4..<45, 1000..<10_000: .regular
    case 0, 3, 10_000..<20_000: .replaceable
    case 20_000..<30_000: .ephemeral
    case 30_000..<40_000: .addressable
    default: .unclassified
    }
  }
}
