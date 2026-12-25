/// A NIP-01 subscription filter with local matching.
///
/// Every condition that is present must match; an empty list matches nothing (it is not the same as an absent one).
/// `limit` only shapes a relay's initial answer and is never applied by `matches(_:)`.
public struct Filter: Hashable, Sendable {
  public var ids: [EventID]?
  public var authors: [PublicKey]?
  public var kinds: [Int]?
  /// Tag conditions keyed by the single-letter tag name (`"e"` for `#e`).
  public var tagValues: [String: [String]]
  public var since: Int64?
  public var until: Int64?
  public var limit: Int?
  /// A search text (NIP-50). What it finds is for the relay asked to say, which reads it by rules of its own.
  public var search: String?

  public init(
    ids: [EventID]? = nil, authors: [PublicKey]? = nil, kinds: [Int]? = nil, tagValues: [String: [String]] = [:],
    since: Int64? = nil, until: Int64? = nil, limit: Int? = nil, search: String? = nil
  ) {
    self.ids = ids
    self.authors = authors
    self.kinds = kinds
    self.tagValues = tagValues
    self.since = since
    self.until = until
    self.limit = limit
    self.search = search
  }

  /// True when the event matches every condition of this filter (NIP-01). `limit` is ignored. No event matches a
  /// search: by its other fields alone every post would.
  public func matches(_ event: Event) -> Bool { search == nil && admits(event) }

  /// Whether a relay may answer this filter with the event: `matches`, but a search text says nothing against it.
  public func admits(_ event: Event) -> Bool {
    (ids?.contains(event.id) ?? true) && (authors?.contains(event.pubkey) ?? true)
      && (kinds?.contains(event.kind) ?? true) && event.createdAt >= (since ?? .min)
      && event.createdAt <= (until ?? .max)
      && tagValues.allSatisfy { name, values in Self.event(event, hasTag: name, valueIn: values) }
  }

  /// Only the first value of a tag is indexed. Values compare by their bytes, as relays compare them, not by Swift's
  /// canonical string equivalence.
  private static func event(_ event: Event, hasTag name: String, valueIn values: [String]) -> Bool {
    event.tags.contains { tag in
      guard tag.name == name, let value = tag.value else { return false }
      return values.contains { $0.utf8.elementsEqual(value.utf8) }
    }
  }

  static func isValidTagFilterKey(_ key: String) -> Bool {
    guard key.utf8.count == 1, let byte = key.utf8.first else { return false }
    return (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
      || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
  }

  /// The filter as a JSON object with a stable key order (ids, authors, kinds, tags by name, since, until, limit,
  /// search).
  public func jsonBytes() throws(NostrEncodingError) -> [UInt8] {
    var writer = JSONWriter()
    try write(to: &writer)
    return writer.bytes
  }

  func write(to writer: inout JSONWriter) throws(NostrEncodingError) {
    var members: [(String, Member)] = []
    if let ids { members.append(("ids", .strings(ids.map(\.hex)))) }
    if let authors { members.append(("authors", .strings(authors.map(\.hex)))) }
    if let kinds { members.append(("kinds", .integers(kinds.map(Int64.init)))) }
    for name in tagValues.keys.sorted() {
      guard Self.isValidTagFilterKey(name) else { throw .invalidTagFilterKey(name) }
      members.append(("#" + name, .strings(tagValues[name] ?? [])))
    }
    writer.raw("{")
    for (offset, (key, member)) in (members + singles).enumerated() {
      if offset > 0 { writer.raw(",") }
      writer.string(key)
      writer.raw(":")
      member.write(to: &writer)
    }
    writer.raw("}")
  }

  /// The members with one value, in their order.
  private var singles: [(String, Member)] {
    let singles: [(String, Member?)] = [
      ("since", since.map(Member.integer)), ("until", until.map(Member.integer)),
      ("limit", limit.map { .integer(Int64($0)) }), ("search", search.map(Member.string)),
    ]
    return singles.compactMap { key, member in member.map { (key, $0) } }
  }

  private enum Member {
    case strings([String])
    case integers([Int64])
    case integer(Int64)
    case string(String)

    func write(to writer: inout JSONWriter) {
      switch self {
      case .strings(let strings): writer.stringArray(strings)
      case .integer(let value): writer.integer(value)
      case .string(let value): writer.string(value)
      case .integers(let values):
        writer.raw("[")
        for (offset, value) in values.enumerated() {
          if offset > 0 { writer.raw(",") }
          writer.integer(value)
        }
        writer.raw("]")
      }
    }
  }

  /// Decodes a filter object. Unknown keys are an error, as a relay would refuse them.
  public init(json: some Sequence<UInt8>) throws(NostrDecodingError) {
    try self.init(node: try JSONParser.parse(Array(json)))
  }

  /// Decodes a filter object, or an array of them as a `REQ` lists them.
  public static func list(json: some Sequence<UInt8>) throws(NostrDecodingError) -> [Filter] {
    let node = try JSONParser.parse(Array(json))
    guard let nodes = node.arrayValue else { return [try Filter(node: node)] }
    var filters: [Filter] = []
    for node in nodes { filters.append(try Filter(node: node)) }
    return filters
  }

  init(node: JSONNode) throws(NostrDecodingError) {
    guard let members = node.objectValue else { throw .invalidField("filter: expected an object") }
    self.init()
    for (key, value) in members {
      try decodeMember(key, value)
    }
  }

  private mutating func decodeMember(_ key: String, _ value: JSONNode) throws(NostrDecodingError) {
    switch key {
    case "ids": ids = try Self.hexList(value, key, EventID.init(hex:))
    case "authors": authors = try Self.hexList(value, key, PublicKey.init(hex:))
    case "kinds":
      kinds = try Self.list(value, key) { element in
        element.int64Value.flatMap { Event.kindRange.contains(Int(clamping: $0)) ? Int($0) : nil }
      }
    case "since": since = try Self.integer(value, key)
    case "until": until = try Self.integer(value, key)
    case "limit": limit = try Self.count(value, key)
    case "search": search = try Self.text(value, key)
    default:
      let name = String(key.dropFirst())
      guard key.hasPrefix("#"), Self.isValidTagFilterKey(name) else { throw .unknownFilterKey(key) }
      tagValues[name] = try Self.list(value, key) { $0.stringValue }
    }
  }

  private static func count(_ node: JSONNode, _ key: String) throws(NostrDecodingError) -> Int {
    guard let number = node.int64Value, number >= 0, let count = Int(exactly: number) else { throw .invalidField(key) }
    return count
  }

  private static func text(_ node: JSONNode, _ key: String) throws(NostrDecodingError) -> String {
    guard let text = node.stringValue else { throw .invalidField(key) }
    return text
  }

  private static func list<T>(
    _ node: JSONNode, _ key: String, _ make: (JSONNode) -> T?
  ) throws(NostrDecodingError) -> [T] {
    guard let array = node.arrayValue else { throw .invalidField(key) }
    var values: [T] = []
    for element in array {
      guard let value = make(element) else { throw .invalidField(key) }
      values.append(value)
    }
    return values
  }

  private static func integer(_ node: JSONNode, _ key: String) throws(NostrDecodingError) -> Int64 {
    guard let number = node.int64Value else { throw .invalidField(key) }
    return number
  }

  private static func hexList<T>(
    _ node: JSONNode, _ key: String, _ make: (String) -> T?
  ) throws(NostrDecodingError) -> [T] {
    try list(node, key) { $0.stringValue.flatMap(make) }
  }
}
