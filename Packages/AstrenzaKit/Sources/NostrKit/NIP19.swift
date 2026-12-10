/// The coordinate of an addressable or replaceable event, `<kind>:<pubkey>:<d tag>` (NIP-01 `a` tags).
///
/// The `d` identifier compares by its UTF-8 bytes, as relays, `Filter.matches` and the store's addressable key compare
/// it, not by Swift's canonical string equivalence: "café" precomposed and decomposed are two coordinates.
public struct EventCoordinate: Hashable, Sendable, CustomStringConvertible {
  public var kind: Int
  public var pubkey: PublicKey
  /// The `d` tag value; empty for a normal replaceable event.
  public var identifier: String

  public init(kind: Int, pubkey: PublicKey, identifier: String) {
    self.kind = kind
    self.pubkey = pubkey
    self.identifier = identifier
  }

  /// Parses `<kind>:<pubkey>:<d tag>`; the d tag may itself contain colons. Splits on scalars, not characters, so a
  /// d tag that starts with a combining mark does not hide the colon before it.
  public init?(_ string: String) {
    let parts = string.unicodeScalars.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
    guard parts.count == 3, String(parts[0]).utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
      let kind = Int(String(parts[0])), Event.kindRange.contains(kind), let pubkey = PublicKey(hex: String(parts[1]))
    else { return nil }
    self.init(kind: kind, pubkey: pubkey, identifier: String(parts[2]))
  }

  public var description: String { "\(kind):\(pubkey.hex):\(identifier)" }

  public static func == (lhs: EventCoordinate, rhs: EventCoordinate) -> Bool {
    lhs.kind == rhs.kind && lhs.pubkey == rhs.pubkey && lhs.identifier.utf8.elementsEqual(rhs.identifier.utf8)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(kind)
    hasher.combine(pubkey)
    hasher.combine(identifier.utf8.count)
    for byte in identifier.utf8 { hasher.combine(byte) }
  }
}

/// `nprofile`: a public key with relays where the profile is likely found.
public struct ProfilePointer: Hashable, Sendable {
  public var pubkey: PublicKey
  public var relays: [String]

  public init(pubkey: PublicKey, relays: [String] = []) {
    self.pubkey = pubkey
    self.relays = relays
  }
}

/// `nevent`: an event id with optional relays, author and kind.
public struct EventPointer: Hashable, Sendable {
  public var id: EventID
  public var relays: [String]
  public var author: PublicKey?
  public var kind: Int?

  public init(id: EventID, relays: [String] = [], author: PublicKey? = nil, kind: Int? = nil) {
    self.id = id
    self.relays = relays
    self.author = author
    self.kind = kind
  }
}

/// `naddr`: an addressable event coordinate with optional relays.
public struct AddressPointer: Hashable, Sendable {
  public var coordinate: EventCoordinate
  public var relays: [String]

  public init(coordinate: EventCoordinate, relays: [String] = []) {
    self.coordinate = coordinate
    self.relays = relays
  }
}

/// A NIP-19 bech32 entity. Private keys (`nsec`) are deliberately not supported: key handling arrives with the signer
/// (plan M3), and decoding one here would put a secret in a value type that is logged and passed around freely.
public enum NIP19Entity: Hashable, Sendable {
  case npub(PublicKey)
  case note(EventID)
  case nprofile(ProfilePointer)
  case nevent(EventPointer)
  case naddr(AddressPointer)

  private enum TLVType: UInt8 {
    case special = 0
    case relay = 1
    case author = 2
    case kind = 3
  }

  /// Decodes `npub`, `note`, `nprofile`, `nevent` or `naddr` (either all lowercase or all uppercase). Unknown TLV
  /// types are ignored, as NIP-19 asks.
  public init(bech32 string: String) throws(NostrDecodingError) {
    guard let (hrp, data) = Bech32.decode(string) else { throw .invalidBech32("not valid bech32") }
    switch hrp {
    case "npub":
      guard let key = PublicKey(bytes: data) else { throw .invalidBech32("npub is not 32 bytes") }
      self = .npub(key)
    case "note":
      guard let id = EventID(bytes: data) else { throw .invalidBech32("note is not 32 bytes") }
      self = .note(id)
    case "nprofile", "nevent", "naddr":
      self = try Self.decodeTLV(hrp: hrp, records: try Self.records(data))
    case "nsec":
      throw .invalidBech32("nsec is not supported")
    default:
      throw .invalidBech32("unsupported prefix \(hrp)")
    }
  }

  private static func records(_ data: [UInt8]) throws(NostrDecodingError) -> [(UInt8, [UInt8])] {
    var records: [(UInt8, [UInt8])] = []
    var index = 0
    while index < data.count {
      guard index + 2 <= data.count else { throw .invalidBech32("truncated TLV") }
      let type = data[index]
      let length = Int(data[index + 1])
      index += 2
      guard index + length <= data.count else { throw .invalidBech32("truncated TLV") }
      records.append((type, Array(data[index..<(index + length)])))
      index += length
    }
    return records
  }

  private static func decodeTLV(hrp: String, records: [(UInt8, [UInt8])]) throws(NostrDecodingError) -> Self {
    var fields = TLVFields()
    for (rawType, value) in records {
      guard let type = TLVType(rawValue: rawType) else { continue }
      try fields.add(type, value)
    }
    guard let special = fields.special else { throw .invalidBech32("missing TLV 0") }
    switch hrp {
    case "nprofile":
      guard let key = PublicKey(bytes: special) else { throw .invalidBech32("pubkey is not 32 bytes") }
      return .nprofile(ProfilePointer(pubkey: key, relays: fields.relays))
    case "nevent":
      guard let id = EventID(bytes: special) else { throw .invalidBech32("event id is not 32 bytes") }
      return .nevent(EventPointer(id: id, relays: fields.relays, author: fields.author, kind: fields.kind))
    default:
      guard let author = fields.author, let kind = fields.kind,
        let identifier = String(validating: special, as: UTF8.self)
      else { throw .invalidBech32("naddr needs an author, a kind and a text identifier") }
      guard Event.kindRange.contains(kind) else { throw .invalidBech32("naddr kind is out of range") }
      let coordinate = EventCoordinate(kind: kind, pubkey: author, identifier: identifier)
      return .naddr(AddressPointer(coordinate: coordinate, relays: fields.relays))
    }
  }

  /// The known TLV records of an entity; the first of each single-valued type wins.
  private struct TLVFields {
    var special: [UInt8]?
    var relays: [String] = []
    var author: PublicKey?
    var kind: Int?

    mutating func add(_ type: TLVType, _ value: [UInt8]) throws(NostrDecodingError) {
      switch type {
      case .special:
        special = special ?? value
      case .relay:
        // Relays are ASCII; one that is not text is skipped rather than failing the whole entity.
        if let relay = String(validating: value, as: UTF8.self) { relays.append(relay) }
      case .author:
        guard let key = PublicKey(bytes: value) else { throw .invalidBech32("author is not 32 bytes") }
        author = author ?? key
      case .kind:
        guard value.count == 4 else { throw .invalidBech32("kind is not 4 bytes") }
        kind = kind ?? value.reduce(0) { $0 << 8 | Int($1) }
      }
    }
  }

  /// The lowercase bech32 string.
  public func bech32() throws(NostrEncodingError) -> String {
    switch self {
    case .npub(let key):
      return Bech32.encode(hrp: "npub", data: key.bytes)
    case .note(let id):
      return Bech32.encode(hrp: "note", data: id.bytes)
    case .nprofile(let pointer):
      var tlv = TLVWriter()
      try tlv.append(.special, pointer.pubkey.bytes)
      try tlv.append(relays: pointer.relays)
      return Bech32.encode(hrp: "nprofile", data: tlv.bytes)
    case .nevent(let pointer):
      var tlv = TLVWriter()
      try tlv.append(.special, pointer.id.bytes)
      try tlv.append(relays: pointer.relays)
      if let author = pointer.author { try tlv.append(.author, author.bytes) }
      if let kind = pointer.kind { try tlv.append(kind: kind) }
      return Bech32.encode(hrp: "nevent", data: tlv.bytes)
    case .naddr(let pointer):
      var tlv = TLVWriter()
      try tlv.append(.special, Array(pointer.coordinate.identifier.utf8))
      try tlv.append(relays: pointer.relays)
      try tlv.append(.author, pointer.coordinate.pubkey.bytes)
      try tlv.append(kind: pointer.coordinate.kind)
      return Bech32.encode(hrp: "naddr", data: tlv.bytes)
    }
  }

  private struct TLVWriter {
    var bytes: [UInt8] = []

    mutating func append(_ type: TLVType, _ value: [UInt8]) throws(NostrEncodingError) {
      guard value.count <= 255 else { throw .invalidEntity("TLV value over 255 bytes") }
      bytes += [type.rawValue, UInt8(value.count)] + value
    }

    mutating func append(relays: [String]) throws(NostrEncodingError) {
      for relay in relays { try append(.relay, Array(relay.utf8)) }
    }

    mutating func append(kind: Int) throws(NostrEncodingError) {
      guard let value = UInt32(exactly: kind) else { throw .invalidEntity("kind out of range") }
      try append(.kind, [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) })
    }
  }
}
