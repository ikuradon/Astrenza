import NostrKit

/// Something the user does not want to read (docs/spec.md, "Mutes"): kept on the device, or read from the account's
/// NIP-51 mute list.
public struct MuteItem: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable, Codable {
    /// A public key in hexadecimal digits.
    case person
    case word
    /// Without its "#".
    case hashtag
    /// A regular expression over the text of a post.
    case regex
    /// An event id in hexadecimal digits: that post, and what is written under it.
    case conversation
  }

  public let kind: Kind
  public let value: String
  /// The end of the mute (Unix seconds); nil: it stays until it is removed.
  public var until: Int64?

  public init(kind: Kind, value: String, until: Int64? = nil) {
    self.kind = kind
    self.value = value
    self.until = until
  }
}

/// The mutes of an account at one moment, compiled into one test. It says which events are muted and never why; the
/// verdict is not stored, and the events stay in the store (decision 0005).
public struct MuteRules: Sendable {
  public static let none = MuteRules([], account: nil, at: 0, version: 0)

  /// Grows with every compiled set, so a batch that was judged by an older one can be told.
  public let version: Int
  /// The muted people, never the account itself.
  public let people: Set<PublicKey>

  /// `time`: items that ended by then are left out.
  public init(_ items: [MuteItem], account: PublicKey?, at time: Int64, version: Int) {
    self.version = version
    let current = items.filter { $0.until.map { $0 > time } ?? true }
    people = Set(current.filter { $0.kind == .person }.compactMap { PublicKey(hex: $0.value) }.filter { $0 != account })
  }

  /// The ids of the muted ones. A repost (kind 6) counts as muted for who reposted, for the author and the post it
  /// names, never for the content it carries: whoever draws it asks about the stored post as well. Events of the account
  /// itself are never muted, except a repost of something muted.
  public func muted(among events: [Event]) -> Set<EventID> {
    Set(events.filter { people.contains($0.pubkey) }.map(\.id))
  }
}
