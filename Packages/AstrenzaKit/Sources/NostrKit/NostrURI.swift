/// NIP-21 `nostr:` URIs: a NIP-19 entity (never `nsec`) after the scheme.
public enum NostrURI {
  public static let scheme = "nostr:"

  /// Decodes a `nostr:` URI. The scheme is case-insensitive (RFC 3986).
  public static func entity(from uri: String) throws(NostrDecodingError) -> NIP19Entity {
    guard uri.utf8.count > scheme.utf8.count, uri.prefix(scheme.count).lowercased() == scheme else {
      throw .invalidBech32("not a nostr: URI")
    }
    return try NIP19Entity(bech32: String(uri.dropFirst(scheme.count)))
  }

  public static func uri(for entity: NIP19Entity) throws(NostrEncodingError) -> String {
    scheme + (try entity.bech32())
  }

  /// A `nostr:` URI found in text.
  public struct Reference: Hashable, Sendable {
    /// The range of the whole URI, scheme included.
    public var range: Range<String.Index>
    public var entity: NIP19Entity
  }

  /// The decodable `nostr:` URIs in `text`, in order (for example the mentions and quotes of a note's content).
  /// Strings that look like a URI but do not decode are left out. A doubled scheme (`nostr:nostr:<entity>`, a common
  /// paste mistake) yields the inner URI.
  public static func references(in text: String) -> [Reference] {
    let utf8 = text.utf8
    let schemeBytes = Array(scheme.utf8)
    var references: [Reference] = []
    var index = utf8.startIndex
    while index < utf8.endIndex {
      guard let afterScheme = matchScheme(utf8, at: index, schemeBytes) else {
        index = utf8.index(after: index)
        continue
      }
      var end = afterScheme
      while end < utf8.endIndex, isBech32Character(utf8[end]) { end = utf8.index(after: end) }
      if end > afterScheme, let entity = try? NIP19Entity(bech32: String(text[afterScheme..<end])) {
        references.append(Reference(range: index..<end, entity: entity))
        index = end
      } else {
        // Not an entity: look for a scheme again right after this one (`nostr:nostr:...`).
        index = afterScheme
      }
    }
    return references
  }

  /// The index after a case-insensitive `nostr:` starting at `index`, or nil.
  private static func matchScheme(_ utf8: String.UTF8View, at index: String.Index, _ scheme: [UInt8]) -> String.Index? {
    var current = index
    for expected in scheme {
      guard current < utf8.endIndex else { return nil }
      let byte = utf8[current]
      let lowered = (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
      guard lowered == expected else { return nil }
      current = utf8.index(after: current)
    }
    return current
  }

  private static func isBech32Character(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
      || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
  }
}
