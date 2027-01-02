import NostrKit

/// What an account keeps of its notifications, beside its other settings: what was chosen, when its relays were asked
/// last, and what was told already.
public struct AlertBook: Hashable, Sendable {
  public private(set) var choices = AlertChoices()
  /// Nothing dated up to this second is news.
  public private(set) var since: Int64 = 0
  /// When the app was in front last, with somebody's new posts before the user's eyes.
  public private(set) var leftAt: Int64 = 0
  /// When its relays were asked last, and how many times they were.
  public private(set) var askedAt: Int64?
  public private(set) var rounds = 0
  /// What was told, with its date.
  private var announced: [EventID: Int64] = [:]

  static let announcedLimit = 500
  static let announcedAge: Int64 = 14 * 86_400
  /// Of its own relays, those that are ever asked, those asked each time, and how many a look asks.
  static let (relays, firstRelays, relaysAsked) = (8, 2, 3)

  public init() {}

  /// Whoever changes something has the app before them: what came until then is told by the tab's badge.
  public mutating func choose(_ choices: AlertChoices, at now: Int64) { (self.choices, since) = (choices, now) }

  /// The app went away.
  public mutating func left(at now: Int64) { leftAt = now }

  /// The second posts of the chosen people are news after.
  public func postsBegin(at now: Int64) -> Int64 { max(newsBegins(at: now), leftAt) }

  /// Two of the account's own relays each time, and one of the others in turn.
  public func relays<Relay>(of own: [Relay]) -> [Relay] {
    let known = own.prefix(Self.relays)
    guard known.count > Self.relaysAsked else { return Array(known) }
    let others = known.dropFirst(Self.firstRelays)
    return known.prefix(Self.firstRelays) + [others[others.startIndex + rounds % others.count]]
  }

  /// Where the people whose posts are told of write, when none of the `asked` relays is among them: the two most of them
  /// share. `writes`: the relays each of them writes to.
  public static func relays<Relay: Hashable>(beside asked: [Relay], reaching writes: [[Relay]]) -> [Relay] {
    var writes = writes.filter { Set($0).isDisjoint(with: asked) }
    var chosen: [Relay] = []
    while chosen.count < 2 {
      var writers: [Relay: Int] = [:]
      for relays in writes { for relay in Set(relays) { writers[relay, default: 0] += 1 } }
      guard let most = writers.values.max(),
        let next = writes.joined().first(where: { writers[$0] == most })
      else { break }
      chosen.append(next)
      // Whoever writes there is read, but for the second of two: somebody alone is looked for on two of theirs.
      let others = writes.filter { !$0.contains(next) }
      writes = others.isEmpty ? writes.map { $0.filter { $0 != next } } : others
    }
    return chosen
  }

  public mutating func asked(at now: Int64) { (askedAt, rounds) = (now, (rounds + 1) % 1_000) }

  // MARK: What was told

  public func isAnnounced(_ id: EventID) -> Bool { announced[id] != nil }

  /// The second news is dated after. An id that is not kept any more must not be told again.
  public func newsBegins(at now: Int64) -> Int64 { max(since, now - Self.announcedAge) }

  public mutating func announce(_ alerts: [Alert], at now: Int64) {
    announce(alerts.map { ($0.event, $0.at) }, at: now)
  }

  /// What a push server told this account of.
  public mutating func announce(_ pushed: [AlertLog.Entry], at now: Int64) {
    announce(pushed.map { ($0.event, $0.date) }, at: now)
  }

  private mutating func announce(_ events: [(EventID, Int64)], at now: Int64) {
    for (event, date) in events { announced[event] = date }
    since = newsBegins(at: now)
    announced = announced.filter { $0.value > since }
    guard announced.count > Self.announcedLimit else { return }
    let newestFirst = announced.sorted { ($0.value, $0.key) > ($1.value, $1.key) }
    since = newestFirst[Self.announcedLimit].value
    announced = Dictionary(uniqueKeysWithValues: newestFirst.prefix(Self.announcedLimit).filter { $0.value > since })
  }
}

extension AlertBook: Codable {
  private enum Key: String, CodingKey { case choices, since, leftAt, askedAt, rounds, announced }

  public init(from decoder: any Decoder) throws {
    self.init()
    let values = try decoder.container(keyedBy: Key.self)
    choices = try values.decodeIfPresent(AlertChoices.self, forKey: .choices) ?? choices
    since = try values.decodeIfPresent(Int64.self, forKey: .since) ?? since
    leftAt = try values.decodeIfPresent(Int64.self, forKey: .leftAt) ?? leftAt
    askedAt = try values.decodeIfPresent(Int64.self, forKey: .askedAt)
    rounds = max(0, try values.decodeIfPresent(Int.self, forKey: .rounds) ?? 0)
    for (id, date) in try values.decodeIfPresent([String: Int64].self, forKey: .announced) ?? [:] {
      if let id = EventID(hex: id) { announced[id] = date }
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: Key.self)
    try values.encode(choices, forKey: .choices)
    try values.encode(since, forKey: .since)
    try values.encode(leftAt, forKey: .leftAt)
    try values.encodeIfPresent(askedAt, forKey: .askedAt)
    try values.encode(rounds, forKey: .rounds)
    let ids = announced.map { ($0.key.hex, $0.value) }
    try values.encode(Dictionary(uniqueKeysWithValues: ids), forKey: .announced)
  }
}
