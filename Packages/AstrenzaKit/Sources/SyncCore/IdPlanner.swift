import NostrKit
import RelayCore

/// Which relays a by-id read asks for which notes (decision 0002, "Resolvers", by-id reads), pure. Each note's
/// candidates, in order: those the references name (`NoteHints.explicit`, three at most, unless the user turned that
/// off), then `relaysPerReason` each
/// of those that sent a referencing event (`event_seen`: a hint, never proof), of the write relays of the author the
/// references name (its stored kind 10002, else its kind 3 relay map, else the relays the home plan reads it from), and
/// of those whoever wrote the reference reads from (their stored kind 10002: what they quote reached them there). Then
/// the account's own read relays and the bootstrap relays, and last what these limits left out: a note is asked on six
/// relays at most, and a long list of one reason would take all of them. In "own relays" mode only the own read relays
/// (owner decision 9).
///
/// Every candidate is untrusted, the relay lists and `event_seen` included: each passes the relay URL and public-host
/// rules (`RouteDiscovery.usableRelay`: wss, a public host name, no IP literal or local-use name, at most 256
/// bytes), and index relays (any spelling), relays that cannot serve the account and degraded relays are left out.
/// A list that is not stored is not waited for (`NotesAgain`).
///
/// A wave asks each note on at most `relaysPerNote` relays it was not asked on (`mobileDataRelaysPerNote` in mobile
/// data mode, where only relays with a session are asked), at most `relaysPerWave` relays in all, of which at most
/// `newSessionsPerWave` without a session, and at most `notesPerRequest` notes per relay. Relays serving more of the
/// wave's notes go first, then by first appearance. A note whose wanted relays were all cut is asked in the next wave.
public enum IdPlanner {
  public static let relaysPerReason = 2
  public static let relaysPerNote = 3
  public static let mobileDataRelaysPerNote = 2
  public static let relaysPerWave = 6
  public static let newSessionsPerWave = 3
  public static let notesPerRequest = 50

  /// What the planner reads besides the notes and their hints.
  public struct Context: Hashable, Sendable {
    /// The relays that sent each event (`event_seen`), by event id, sorted.
    public var seen: [EventID: [RelayURL]]
    /// Who wrote each referencing event, by its id.
    public var referrers: [EventID: PublicKey]
    /// Stored kind 10002 and kind 3 events of the authors the hints name, and of the referrers (the newest of each
    /// author counts).
    public var lists: [Event]
    /// The relays the home plan reads each author from.
    public var homeRelays: [PublicKey: [RelayURL]]
    public var ownReadRelays: [RelayURL]
    /// The bootstrap relays as configured; the index relays among them are never asked.
    public var bootstrap: [RelayURL]
    public var mode: ReadMode
    public var mobileData: Bool
    /// Relays with a session now: asking them opens none.
    public var open: Set<RelayURL>
    /// Relays not to ask now: those that cannot serve the account, and degraded ones.
    public var unavailable: Set<RelayURL>
    /// The relays the references name are asked (`SyncSettings.asksNamedRelays`).
    public var asksNamed: Bool

    public init(
      seen: [EventID: [RelayURL]] = [:], referrers: [EventID: PublicKey] = [:], lists: [Event] = [],
      homeRelays: [PublicKey: [RelayURL]] = [:],
      ownReadRelays: [RelayURL] = [], bootstrap: [RelayURL] = [], mode: ReadMode = .outbox, mobileData: Bool = false,
      open: Set<RelayURL> = [], unavailable: Set<RelayURL> = [], asksNamed: Bool = true
    ) {
      self.seen = seen
      self.referrers = referrers
      self.lists = lists
      self.homeRelays = homeRelays
      self.ownReadRelays = ownReadRelays
      self.bootstrap = bootstrap
      self.mode = mode
      self.mobileData = mobileData
      self.open = open
      self.unavailable = unavailable
      self.asksNamed = asksNamed
    }
  }

  /// One relay of a wave and the notes it is asked for, in the order the notes were given.
  public struct Assignment: Hashable, Sendable {
    public let relay: RelayURL
    public let ids: [PostName]

    public init(relay: RelayURL, ids: [PostName]) {
      self.relay = relay
      self.ids = ids
    }
  }

  /// Every relay a note may be asked on, in order, each once.
  public static func candidates(_ hints: NoteHints, _ context: Context) -> [RelayURL] {
    func usable(_ relays: [String]) -> [RelayURL] {
      relays.compactMap(RouteDiscovery.usableRelay).filter { relay in
        !BootstrapRelays.isIndex(relay) && !context.unavailable.contains(relay)
          && (!context.mobileData || context.open.contains(relay))
      }
    }
    let own = usable(context.ownReadRelays.map(\.string))
    guard context.mode == .outbox else { return RouteDiscovery.unique(own) }
    var writes: [RelayURL] = []
    if let author = hints.author {
      writes = QueryPlanner.writeRelays(of: author, lists: context.lists)
      if writes.isEmpty { writes = context.homeRelays[author] ?? [] }
    }
    let reads = hints.referencing.compactMap { context.referrers[$0] }.flatMap { person in
      ReadRule.readRelays(of: person, lists: context.lists)
    }
    let seen = hints.referencing.flatMap { context.seen[$0] ?? [] }
    // What strangers name stands in this one place.
    var chosen = RouteDiscovery.unique(usable(context.asksNamed ? hints.explicit : []))
    let reasons = [seen, writes, reads].map { usable($0.map(\.string)) }
    for relays in reasons {
      chosen += RouteDiscovery.unique(relays).filter { !chosen.contains($0) }.prefix(relaysPerReason)
    }
    let others = own + usable(context.bootstrap.map(\.string))
    return RouteDiscovery.unique(chosen + others + reasons.joined())
  }

  /// One wave over `ids` (in order): each note's next relays it was not `asked` on, within the caps. Relays in the
  /// order they were chosen.
  public static func wave(
    _ ids: [PostName], hints: [PostName: NoteHints], context: Context, asked: [PostName: Set<RelayURL>] = [:]
  ) -> [Assignment] {
    let perNote = context.mobileData ? mobileDataRelaysPerNote : relaysPerNote
    var first: [RelayURL: Int] = [:]
    var wanted: [RelayURL: [PostName]] = [:]
    var unique: Set<PostName> = []
    for id in ids where unique.insert(id).inserted {
      let done = asked[id] ?? []
      let next = candidates(hints[id] ?? NoteHints(), context).filter { !done.contains($0) }.prefix(perNote)
      for relay in next {
        if first[relay] == nil { first[relay] = first.count }
        wanted[relay, default: []].append(id)
      }
    }
    let ranked = first.keys.sorted { lhs, rhs in
      let (left, right) = (wanted[lhs]?.count ?? 0, wanted[rhs]?.count ?? 0)
      return left != right ? left > right : (first[lhs] ?? 0) < (first[rhs] ?? 0)
    }
    var chosen: [Assignment] = []
    var newSessions = 0
    for relay in ranked where chosen.count < relaysPerWave {
      if !context.open.contains(relay) {
        guard newSessions < newSessionsPerWave else { continue }
        newSessions += 1
      }
      chosen.append(Assignment(relay: relay, ids: Array((wanted[relay] ?? []).prefix(notesPerRequest))))
    }
    return chosen
  }
}
