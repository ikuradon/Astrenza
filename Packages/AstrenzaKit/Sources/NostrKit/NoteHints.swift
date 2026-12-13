/// Where a note referenced by id may be found (decision 0002, "Resolvers", by-id reads): what the referencing events
/// say about it. Every part is untrusted: a relay string passes the relay URL and public-host rules before it is asked,
/// and none of it decides that a note was found.
public struct NoteHints: Hashable, Sendable {
  /// The relays the references name, as written: a `q` tag's relay, an `nevent`'s relays, a repost's `e` tag relay.
  /// Each once (compared by bytes), at most `NoteHints.relayLimit`.
  public private(set) var explicit: [String]
  /// The note's author, as a reference names it (a repost's `p` tag, a `q` tag's key, an `nevent`'s author).
  public var author: PublicKey?
  /// The events that reference the note, each once: the relays that sent them are hints too (`event_seen`).
  public private(set) var referencing: [EventID]

  /// Explicit relays one note keeps: as many as the parser keeps per reference (`ContentLimits.relayHints`).
  public static let relayLimit = 3

  public init(explicit: [String] = [], author: PublicKey? = nil, referencing: [EventID] = []) {
    self.explicit = []
    self.author = author
    self.referencing = []
    add(explicit: explicit)
    for id in referencing where !self.referencing.contains(id) { self.referencing.append(id) }
  }

  /// Adds relays after the ones kept, each once by bytes, up to `relayLimit`.
  public mutating func add(explicit relays: [String]) {
    for relay in relays where explicit.count < Self.relayLimit {
      guard !relay.isEmpty, !explicit.contains(where: { $0.utf8.elementsEqual(relay.utf8) }) else { continue }
      explicit.append(relay)
    }
  }

  /// The hints of two references to the same note, in order: this one's relays first, its author unless it names none,
  /// both referencing lists.
  public func merged(with other: NoteHints) -> NoteHints {
    var merged = self
    merged.add(explicit: other.explicit)
    merged.author = author ?? other.author
    for id in other.referencing where !merged.referencing.contains(id) { merged.referencing.append(id) }
    return merged
  }
}
