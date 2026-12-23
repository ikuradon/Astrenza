/// An event nobody signed: what a sealed message carries (NIP-59 calls it a rumor). Whoever reads one knows who wrote it
/// only from what it came in, and takes its id from its fields, never from what it says.
public struct UnsignedEvent: Hashable, Sendable {
  public let pubkey: PublicKey
  public let createdAt: Int64
  public let kind: Int
  public let tags: [Tag]
  public let content: String

  public init(pubkey: PublicKey, createdAt: Int64, kind: Int, tags: [Tag], content: String) {
    self.pubkey = pubkey
    self.createdAt = createdAt
    self.kind = kind
    self.tags = tags
    self.content = content
  }

  /// Decodes one event JSON object, checked as `Event` checks its fields. An `id` or a `sig` in it is not read.
  public init(json: String) throws(NostrDecodingError) {
    try self.init(fields: Self.fields(of: JSONParser.parse(Array(json.utf8))))
  }

  /// Its JSON object, with the id it has.
  public func json(id: EventID) -> String { String(validating: json(id: id, sig: nil), as: UTF8.self) ?? "" }

  /// The tags named `name`, in order.
  public func tags(named name: String) -> [Tag] { tags.filter { $0.name == name } }

  /// Keys are unique (the parser refuses duplicates); fields no event has are left out.
  static func fields(of node: JSONNode) throws(NostrDecodingError) -> [String: JSONNode] {
    guard let members = node.objectValue else { throw .invalidField("event: expected an object") }
    var fields: [String: JSONNode] = [:]
    for (key, value) in members { fields[key] = value }
    return fields
  }

  init(fields: [String: JSONNode]) throws(NostrDecodingError) {
    func field(_ name: String) throws(NostrDecodingError) -> JSONNode {
      guard let node = fields[name] else { throw .missingField(name) }
      return node
    }
    pubkey = try hexField(try field("pubkey"), "pubkey", PublicKey.init(hex:))
    guard let createdAt = try field("created_at").int64Value else { throw .invalidField("created_at") }
    self.createdAt = createdAt
    guard let kind = try field("kind").int64Value, Event.kindRange.contains(Int(clamping: kind)) else {
      throw .invalidField("kind")
    }
    self.kind = Int(kind)
    tags = try Self.decodeTags(try field("tags"))
    guard let content = try field("content").stringValue else { throw .invalidField("content") }
    self.content = content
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

  func json(id: EventID, sig: Signature?) -> [UInt8] {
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
    if let sig {
      writer.raw(",\"sig\":")
      writer.string(sig.hex)
    }
    writer.raw("}")
    return writer.bytes
  }
}

/// The value of a field that holds the lowercase hex of `T`.
func hexField<T>(_ node: JSONNode, _ key: String, _ make: (String) -> T?) throws(NostrDecodingError) -> T {
  guard let string = node.stringValue, let value = make(string) else { throw .invalidField(key) }
  return value
}
