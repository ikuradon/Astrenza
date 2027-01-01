import NostrKit
import RelayCore

/// Which relays an event the account wrote goes to (decision 0002, "Outbox"), pure: the write relays of the account's
/// newest kind 10002 first, then some read relays of each person the event is for (its `p` tags, `relaysPerPerson(for:)`),
/// from their newest kind 10002, else the relays the `p` tags name. At most `relayLimit` relays in all; the people are
/// served in rounds, so one with a long list takes nobody else's place, and a relay chosen for someone else counts for
/// everyone who reads it. Every URL passes `RouteDiscovery.usableRelay`, and index relays are left out: they hold relay
/// lists, not notes. The account's reading mode and budget play no part: a person's read relay is where they look for
/// answers.
public enum PublishPlanner {
  static let relaysPerPerson = 2
  /// Of a reply or a quote that is for one or two people.
  static let relaysOfFewPeople = 4
  public static let relayLimit = 20

  /// How many read relays of each person it goes to. Two miss somebody while both are down, and a reply is what they would
  /// miss: for few people it costs little to go to more of them. A reaction or a repost is not worth the connections. A
  /// deletion of a post goes as far as a reply, since what it deletes may have been one.
  static func relaysPerPerson(for event: Event) -> Int {
    let isAnswer =
      switch event.kind {
      case 1: event.replyReferences != nil || !event.quotes.isEmpty
      case 5: event.tags(named: "k").contains { $0.value == "1" }
      default: false
      }
    return isAnswer && people(of: event).count <= 2 ? relaysOfFewPeople : relaysPerPerson
  }

  /// The people the event is for: the keys of its `p` tags, each once, without its author. None for what the account
  /// says of itself, and for its lists of people: they name people without being for them. None for a wrapped message
  /// either, which must not go where people read posts (`MessageRoutes`). None for a protected post (NIP-70): it stays on
  /// the account's own relays, and nobody is asked for anybody's.
  public static func people(of event: Event) -> [PublicKey] {
    guard AccountRecord(rawValue: event.kind) == nil, event.kind != MessageRoutes.wrapKind,
      !PeopleList.kinds.contains(event.kind), !event.isProtected
    else { return [] }
    var seen: Set<PublicKey> = [event.pubkey]
    return event.tags(named: "p").compactMap { $0.value.flatMap(PublicKey.init(hex:)) }
      .filter { seen.insert($0).inserted }
  }

  /// The usable write relays of the newest kind 10002 of `account` among `lists`, in its order. Empty: the account has
  /// no relay to write to.
  public static func writeRelays(of account: PublicKey, lists: [Event]) -> [RelayURL] {
    RouteDiscovery.newest(lists, kind: RelayLists.relayListKind)[account]
      .map { RouteDiscovery.writeRelays(RelayLists.entries(relayList: $0)) } ?? []
  }

  /// The relays of `event`, in the order they are tried. `lists`: the stored kind 10002 of its author and its people.
  /// `keeping`: relays it goes to already, or must go to (those that may hold what it deletes); they come after the
  /// account's own. Without `reachingPeople`, only these two (while a person's list is still asked for). `indexes`: the
  /// index relays, for what the account says of itself only (`AccountRecord`). A new device looks for them there, and would take
  /// an old one for the newest. A relay list goes to the write relays it names and to those of the list before it,
  /// where others would go on reading the old one: each list has the limit for itself. `takesHints`: a person without a
  /// list is reached on the relays the `p` tags name; not in "My relays only", which takes nobody's word for a relay.
  /// A deletion goes to all of `keeping`, however many: the post would stay on the others.
  public static func relays(
    for event: Event, lists: [Event], keeping: [RelayURL] = [], reachingPeople: Bool = true, indexes: [RelayURL] = [],
    takesHints: Bool = true
  ) -> [RelayURL] {
    let own = writeRelays(of: event.pubkey, lists: lists).prefix(relayLimit)
    if event.kind == RelayLists.relayListKind {
      let new = writeRelays(of: event.pubkey, lists: [event])
      return RouteDiscovery.unique(new.prefix(relayLimit) + indexes + own + keeping)
    }
    // The index relays beside the limit: a long list of write relays must not leave them out.
    let indexes = AccountRecord(rawValue: event.kind) == nil ? [] : indexes
    let limit = event.kind == 5 ? own.count + keeping.count : relayLimit + indexes.count
    var chosen = Array(RouteDiscovery.unique(own + indexes + keeping).prefix(limit))
    guard reachingPeople else { return chosen }
    let newest = RouteDiscovery.newest(lists, kind: RelayLists.relayListKind)
    let candidates = people(of: event).map { person in
      let listed = usable((newest[person].map(RelayLists.entries(relayList:)) ?? []).filter(\.read).map(\.url))
      return listed.isEmpty && takesHints ? usable(hints(for: person, in: event)) : listed
    }
    for round in 1...relaysPerPerson(for: event) {
      for relays in candidates where chosen.count < relayLimit {
        guard relays.count(where: chosen.contains) < round, let next = relays.first(where: { !chosen.contains($0) })
        else { continue }
        chosen.append(next)
      }
    }
    return chosen
  }

  /// The relays the event's `p` tags name for a person.
  private static func hints(for person: PublicKey, in event: Event) -> [String] {
    event.tags(named: "p").filter { $0.value == person.hex }.compactMap { $0[2] }
  }

  private static func usable(_ urls: [String]) -> [RelayURL] {
    RouteDiscovery.unique(urls.compactMap(RouteDiscovery.usableRelay)).filter { !BootstrapRelays.isIndex($0) }
  }
}
