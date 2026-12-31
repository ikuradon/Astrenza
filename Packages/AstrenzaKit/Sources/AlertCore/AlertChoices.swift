import NostrKit

/// What an account is told of.
public struct AlertChoices: Hashable, Sendable {
  public enum Source: String, Hashable, Sendable, CaseIterable {
    case everyone
    case follows
  }

  public var isOn = true
  public var kinds: Set<AlertKind> = [.reply, .mention, .quote, .zap]
  public var from = Source.everyone
  /// Whose new posts are told of, followed or not. They stay on the device.
  public var people: [PublicKey] = []
  public var tellsAnything: Bool { isOn && !(kinds.isEmpty && people.isEmpty) }

  /// Each look asks for all of them at once.
  public static let peopleLimit = 20

  public init() {}
}

/// As it is stored. What a later version wrote and this one does not know is no choice.
extension AlertChoices: Codable {
  private enum Key: String, CodingKey { case isOn, kinds, from, people }

  public init(from decoder: any Decoder) throws {
    self.init()
    let values = try decoder.container(keyedBy: Key.self)
    isOn = try values.decodeIfPresent(Bool.self, forKey: .isOn) ?? isOn
    if let words = try values.decodeIfPresent([String].self, forKey: .kinds) {
      kinds = Set(words.compactMap(AlertKind.init))
    }
    from = try values.decodeIfPresent(String.self, forKey: .from).flatMap(Source.init) ?? from
    let people = try values.decodeIfPresent([String].self, forKey: .people)?.compactMap(PublicKey.init(hex:)) ?? []
    self.people = Array(people.prefix(Self.peopleLimit))
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(isOn, forKey: .isOn)
    try values.encode(kinds.map(\.rawValue).sorted(), forKey: .kinds)
    try values.encode(from.rawValue, forKey: .from)
    try values.encode(people.map(\.hex), forKey: .people)
  }
}
