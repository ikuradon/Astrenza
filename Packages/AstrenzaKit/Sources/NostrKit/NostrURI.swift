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
}
