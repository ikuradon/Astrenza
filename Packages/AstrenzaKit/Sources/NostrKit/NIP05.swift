/// A NIP-05 address, `name@domain` (or a bare `domain`, which means `_@domain`). Pure parsing: the lookup itself
/// (HTTPS, redirects refused) is the shell's.
///
/// The address is lower-cased. The name may hold only `a-z`, `0-9`, `-`, `_` and `.` (NIP-05). The domain is a host
/// name of ASCII labels (letters, digits, `-`), at least two of them, with no port, path, user info or IP literal; a
/// shell checks it against its own public-host rule before it asks the network.
public struct NIP05Address: Hashable, Sendable, CustomStringConvertible {
  public let name: String
  public let domain: String

  /// Longer addresses are refused.
  public static let maximumLength = 254

  public init?(_ text: String) {
    let lowered = text.lowercased()
    guard !lowered.isEmpty, lowered.utf8.count <= Self.maximumLength, lowered.allSatisfy(\.isASCII) else { return nil }
    let parts = lowered.split(separator: "@", omittingEmptySubsequences: false)
    let name: Substring
    let domain: Substring
    switch parts.count {
    case 1: (name, domain) = ("_", parts[0])
    case 2: (name, domain) = (parts[0], parts[1])
    default: return nil
    }
    guard !name.isEmpty, name.allSatisfy(Self.isNameCharacter), Self.isDomain(domain) else { return nil }
    self.name = String(name)
    self.domain = String(domain)
  }

  public var description: String { "\(name)@\(domain)" }

  /// As people write it: the domain alone where it stands for one person (`_`).
  public var shown: String { name == "_" ? domain : description }

  /// The document's path and query on the domain: `/.well-known/nostr.json?name=<name>` (the name needs no escaping).
  public var documentPath: String { "/.well-known/nostr.json?name=\(name)" }

  private static func isNameCharacter(_ character: Character) -> Bool {
    character.isASCII && (character.isLetter || character.isNumber || "-_.".contains(character))
  }

  private static func isDomain(_ domain: Substring) -> Bool {
    let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2, let last = labels.last, !last.allSatisfy(\.isNumber) else { return false }
    return labels.allSatisfy { label in
      !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
        && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
  }
}

/// The parts of a NIP-05 document (`/.well-known/nostr.json`) the client uses, read with the strict JSON reader
/// (duplicate keys, trailing data and invalid UTF-8 fail the document).
///
/// `names` maps names, lower-cased as in an address, to public keys; an entry whose value is not a lowercase
/// 64-character hex key is left out (the name then does not resolve). `relays` maps public keys to relay URLs as
/// written (the router validates them); an entry that is not an array of strings is left out.
public struct NIP05Document: Hashable, Sendable {
  public var names: [String: PublicKey] = [:]
  public var relays: [PublicKey: [String]] = [:]

  public init(names: [String: PublicKey] = [:], relays: [PublicKey: [String]] = [:]) {
    self.names = names
    self.relays = relays
  }

  public init(json: some Sequence<UInt8>) throws(NostrDecodingError) {
    let root = try JSONParser.parse(Array(json))
    guard let members = root.objectValue else { throw .invalidField("nip05: expected an object") }
    self.init()
    for (key, value) in members {
      switch key {
      case "names": names = try Self.names(value)
      case "relays": relays = Self.relays(value)
      default: continue
      }
    }
  }

  private static func names(_ node: JSONNode) throws(NostrDecodingError) -> [String: PublicKey] {
    guard let entries = node.objectValue else { throw .invalidField("nip05: names is not an object") }
    var names: [String: PublicKey] = [:]
    for (name, key) in entries {
      guard let hex = key.stringValue, let publicKey = PublicKey(hex: hex) else { continue }
      // Names are the same in capitals (NIP-05), and some documents have them. One written without any goes first.
      let lowered = name.lowercased()
      if lowered == name || names[lowered] == nil { names[lowered] = publicKey }
    }
    return names
  }

  private static func relays(_ node: JSONNode) -> [PublicKey: [String]] {
    var relays: [PublicKey: [String]] = [:]
    for (hex, list) in node.objectValue ?? [] {
      guard let publicKey = PublicKey(hex: hex), let array = list.arrayValue else { continue }
      let urls = array.compactMap(\.stringValue)
      if urls.count == array.count { relays[publicKey] = urls }
    }
    return relays
  }

  /// The key the document gives the address's name, and that key's relays (empty when it lists none).
  public func resolve(_ address: NIP05Address) -> (publicKey: PublicKey, relays: [String])? {
    guard let publicKey = names[address.name] else { return nil }
    return (publicKey, relays[publicKey] ?? [])
  }
}

/// The parts of a kind 0 profile the client shows before it has a profile resolver (the entry screen, M2b-5): read
/// leniently from the content's JSON object (a field of the wrong type reads as absent), with the strict JSON reader
/// (content that is not one JSON object has no metadata).
public struct ProfileMetadata: Hashable, Sendable {
  public var name: String?
  public var displayName: String?
  /// The avatar URL as written (not fetched or validated here).
  public var picture: String?
  /// The profile's header image URL as written (not fetched or validated here).
  public var banner: String?
  public var nip05: String?
  /// The profile's bio as written.
  public var about: String?
  /// The profile's website as written (not validated here).
  public var website: String?

  public init(
    name: String? = nil, displayName: String? = nil, picture: String? = nil, banner: String? = nil,
    nip05: String? = nil, about: String? = nil, website: String? = nil
  ) {
    self.name = name
    self.displayName = displayName
    self.picture = picture
    self.banner = banner
    self.nip05 = nip05
    self.about = about
    self.website = website
  }

  /// Nil when the event is not kind 0 or its content is not one JSON object.
  public init?(event: Event) {
    guard event.kind == 0, let root = try? JSONParser.parse(Array(event.content.utf8)),
      let members = root.objectValue
    else { return nil }
    self.init()
    for (key, value) in members {
      let text = value.stringValue.flatMap { $0.isEmpty ? nil : $0 }
      switch key {
      case "name": name = text
      case "display_name": displayName = text
      case "picture": picture = text
      case "banner": banner = text
      case "nip05": nip05 = text
      case "about": about = text
      case "website": website = text
      default: continue
      }
    }
  }

  /// What to call the author: the display name, else the name.
  public var shownName: String? { displayName ?? name }
}
