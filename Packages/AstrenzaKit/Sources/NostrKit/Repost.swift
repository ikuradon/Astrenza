/// A NIP-18 repost: kind 6 (of a kind 1 note) or kind 16 (generic).
public struct Repost: Hashable, Sendable {
  /// The reposted event from the first readable `e` tag.
  public var target: EventReference?
  /// The coordinate from the `a` tag when a replaceable event is reposted.
  public var address: EventCoordinate?
  /// The reposted event's kind: 1 for kind 6, the `k` tag for kind 16.
  public var repostedKind: Int?
  /// The reposted event's author from the first readable `p` tag.
  public var targetAuthor: PublicKey?
  /// The stringified reposted event from `content`, when not empty. Untrusted until decoded and verified.
  public var embeddedJSON: String?

  public static let kinds: Set<Int> = [6, 16]

  /// Nil unless the event is kind 6 or 16.
  public init?(event: Event) {
    guard Self.kinds.contains(event.kind) else { return nil }
    target = event.tags.lazy.compactMap(EventReference.init(eTag:)).first
    address = event.tags.lazy.filter { $0.name == "a" }.compactMap { $0.value.flatMap(EventCoordinate.init) }.first
    targetAuthor = event.tags.lazy.filter { $0.name == "p" }.compactMap { $0.value.flatMap(PublicKey.init(hex:)) }.first
    if event.kind == 6 {
      repostedKind = 1
    } else {
      repostedKind = event.tags.first { $0.name == "k" }?.value.flatMap { Int($0) }
    }
    embeddedJSON = event.content.isEmpty ? nil : event.content
  }

  /// Decodes the embedded event. Its id and signature are not checked here: verify it like any other event, and
  /// check it matches `target` before showing it.
  public func embeddedEvent() throws(NostrDecodingError) -> Event? {
    guard let embeddedJSON else { return nil }
    return try Event(json: embeddedJSON)
  }
}
