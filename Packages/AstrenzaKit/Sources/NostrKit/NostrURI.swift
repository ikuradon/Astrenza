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

  /// What an address somebody typed or pasted names, with the scheme or without.
  public static func entity(typed text: String) -> NIP19Entity? {
    let isURI = text.utf8.count > scheme.utf8.count && text.prefix(scheme.count).lowercased() == scheme
    return try? NIP19Entity(bech32: isURI ? String(text.dropFirst(scheme.count)) : text)
  }

  public static func uri(for entity: NIP19Entity) throws(NostrEncodingError) -> String {
    scheme + (try entity.bech32())
  }

  /// The notes a text links to with `nostr:note1` or `nostr:nevent1`, in any case.
  public static func notes(linkedIn text: String) -> Set<EventID> { Set(posts(linkedIn: text).compactMap(\.id)) }

  /// The notes a text links to, and the articles, with `nostr:naddr1`.
  public static func posts(linkedIn text: String) -> Set<PostName> {
    let bytes = Array(text.utf8)
    let scheme = Array(scheme.utf8)
    var posts: Set<PostName> = []
    var index = 0
    while let colon = bytes[index...].firstIndex(of: UInt8(ascii: ":")) {
      index = colon + 1
      guard index >= scheme.count,
        zip(bytes[(index - scheme.count)..<index], scheme).allSatisfy({ $0 | 0x20 == $1 | 0x20 })
      else { continue }
      let end = bytes[index...].firstIndex { !isLetterOrDigit($0) } ?? bytes.endIndex
      // Letters and digits only.
      let entity = String(bytes[index..<end].map { Character(UnicodeScalar($0)) })
      if let post = (try? NIP19Entity(bech32: entity))?.post { posts.insert(post) }
      index = end
    }
    return posts
  }

  private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
      UInt8(ascii: "A")...UInt8(ascii: "Z"):
      true
    default: false
    }
  }
}
