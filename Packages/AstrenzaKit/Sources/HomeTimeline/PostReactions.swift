import NostrKit

/// What people did with a post, from stored events: who reacted, by emoji, and who reposted it. Each person counts once
/// for an emoji, whatever they or their clients sent twice, and may count for several. Pure.
public struct PostReactions: Hashable, Sendable {
  /// Those who reacted with one emoji.
  public struct Group: Hashable, Sendable, Identifiable {
    public let emoji: ReactionEmoji
    /// The last to react first.
    public let people: [PublicKey]
    /// The set of emoji it is from, as the first of them says who names one.
    public let set: EventCoordinate?

    public var id: String { emoji.id }

    public init(emoji: ReactionEmoji, people: [PublicKey], set: EventCoordinate? = nil) {
      (self.emoji, self.people, self.set) = (emoji, people, set)
    }
  }

  /// The emoji of the most people first, then the heart, then the one that came first.
  public let groups: [Group]
  /// The last to repost first.
  public let reposters: [PublicKey]
  /// When each of them did it.
  private let times: [Act: Int64]

  public static let none = PostReactions(to: nil, among: [])
  /// What it is read from: reposts, reactions and the reposts of other kinds.
  public static let kinds = [6, 7, 16]

  /// The post a reaction or a repost is about.
  public static func target(of event: Event) -> EventID? {
    Repost(event: event)?.target?.id ?? (event.kind == 7 ? HomeActivity.target(of: event)?.id : nil)
  }

  /// The reactions and reposts of `post` `among` some events. A deletion among them counts only for its author's own
  /// (NIP-09). `leftOut`: whose do not count, the muted people.
  public init(
    to post: EventID?, among events: [Event], leftOut: Set<PublicKey> = [], loadable: (String) -> Bool = { _ in true }
  ) {
    var takenBack: Set<TakenBack> = []
    for event in events where event.kind == 5 {
      for case let id? in event.tags.lazy.filter({ $0.name == "e" }).map({ $0.value.flatMap(EventID.init(hex:)) }) {
        takenBack.insert(TakenBack(id: id, author: event.pubkey))
      }
    }
    var people: [ReactionEmoji: [PublicKey]] = [:]
    var emoji: [ReactionEmoji] = []
    var sets: [ReactionEmoji: EventCoordinate] = [:]
    var reposters: [PublicKey] = []
    var times: [Act: Int64] = [:]
    for event in events.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) })
    where !leftOut.contains(event.pubkey) && !takenBack.contains(TakenBack(id: event.id, author: event.pubkey)) {
      guard Self.kinds.contains(event.kind), Self.target(of: event) == post else { continue }
      let reaction = ReactionEmoji(reaction: event, loadable: loadable)
      // A dislike is no reaction to show.
      let act = Act(person: event.pubkey, emoji: reaction)
      guard reaction != nil || event.kind != 7, times[act] == nil else { continue }
      times[act] = event.createdAt
      guard let reaction else {
        reposters.append(event.pubkey)
        continue
      }
      if people[reaction] == nil { emoji.append(reaction) }
      people[reaction, default: []].append(event.pubkey)
      if sets[reaction] == nil, let set = reaction.custom?.setAddress, set.kind == EmojiList.setKind {
        sets[reaction] = set
      }
    }
    self.reposters = reposters.reversed()
    self.times = times
    let places = Dictionary(uniqueKeysWithValues: emoji.enumerated().map { ($1, $0) })
    func isBefore(_ lhs: Group, _ rhs: Group) -> Bool {
      if lhs.people.count != rhs.people.count { return lhs.people.count > rhs.people.count }
      if (lhs.emoji == .heart) != (rhs.emoji == .heart) { return lhs.emoji == .heart }
      return places[lhs.emoji, default: 0] < places[rhs.emoji, default: 0]
    }
    groups = emoji.map { Group(emoji: $0, people: people[$0, default: []].reversed(), set: sets[$0]) }
      .sorted(by: isBefore)
  }

  /// The second somebody reacted in with `emoji`, as they say it, or reposted the post (`nil`).
  public func time(of person: PublicKey, reacting emoji: ReactionEmoji?) -> Int64? {
    times[Act(person: person, emoji: emoji)]
  }

  private struct TakenBack: Hashable {
    let id: EventID
    let author: PublicKey
  }

  private struct Act: Hashable {
    let person: PublicKey
    /// `nil` for a repost.
    let emoji: ReactionEmoji?
  }
}
