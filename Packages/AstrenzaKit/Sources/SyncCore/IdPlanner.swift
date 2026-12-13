import NostrKit
import RelayCore

/// Which relays a by-id read asks for which notes (decision 0002, "Resolvers", by-id reads), pure. Each note's
/// candidates, in order: the relays the references name (`NoteHints.explicit`), the relays that sent a referencing
/// event (`event_seen`: a hint, never proof), the write relays of the author the references name (its stored kind
/// 10002, else its kind 3 relay map, else the relays the home plan reads it from), the account's own read relays,
/// then the bootstrap relays. In "own relays" mode only the own read relays (owner decision 9).
///
/// Every candidate is untrusted, the relay lists and `event_seen` included: each passes the relay URL and public-host
/// rules (`RouteDiscovery.usableRelay`: ws or wss, a public host name, no IP literal or local-use name, at most 256
/// bytes), and index relays (any spelling), relays that cannot serve the account and degraded relays are left out.
/// No list is fetched for an author whose relay list is not stored.
///
/// A wave asks each note on at most `relaysPerNote` relays it was not asked on (`mobileDataRelaysPerNote` in mobile
/// data mode, where only relays with a session are asked), at most `relaysPerWave` relays in all, of which at most
/// `newSessionsPerWave` without a session, and at most `notesPerRequest` notes per relay. Relays serving more of the
/// wave's notes go first, then by first appearance. A note whose wanted relays were all cut is asked in the next wave.
public enum IdPlanner {
  public static let relaysPerNote = 3
  public static let mobileDataRelaysPerNote = 2
  public static let relaysPerWave = 6
  public static let newSessionsPerWave = 3
  public static let notesPerRequest = 50

  /// What the planner reads besides the notes and their hints.
  public struct Context: Hashable, Sendable {
    /// The relays that sent each event (`event_seen`), by event id, sorted.
    public var seen: [EventID: [RelayURL]]
    /// Stored kind 10002 and kind 3 events of the authors the hints name (the newest of each author counts).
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

    public init(
      seen: [EventID: [RelayURL]] = [:], lists: [Event] = [], homeRelays: [PublicKey: [RelayURL]] = [:],
      ownReadRelays: [RelayURL] = [], bootstrap: [RelayURL] = [], mode: ReadMode = .outbox, mobileData: Bool = false,
      open: Set<RelayURL> = [], unavailable: Set<RelayURL> = []
    ) {
      self.seen = seen
      self.lists = lists
      self.homeRelays = homeRelays
      self.ownReadRelays = ownReadRelays
      self.bootstrap = bootstrap
      self.mode = mode
      self.mobileData = mobileData
      self.open = open
      self.unavailable = unavailable
    }
  }

  /// One relay of a wave and the notes it is asked for, in the order the notes were given.
  public struct Assignment: Hashable, Sendable {
    public let relay: RelayURL
    public let ids: [EventID]

    public init(relay: RelayURL, ids: [EventID]) {
      self.relay = relay
      self.ids = ids
    }
  }

  /// Every relay a note may be asked on, in order, each once.
  public static func candidates(_ hints: NoteHints, _ context: Context) -> [RelayURL] {
    let steps: [[String]]
    if context.mode == .ownRelays {
      steps = [context.ownReadRelays.map(\.string)]
    } else {
      let seen = hints.referencing.flatMap { context.seen[$0] ?? [] }
      var author: [RelayURL] = []
      if let key = hints.author {
        author = QueryPlanner.writeRelays(of: key, lists: context.lists)
        if author.isEmpty { author = context.homeRelays[key] ?? [] }
      }
      steps = [
        hints.explicit, seen.map(\.string), author.map(\.string), context.ownReadRelays.map(\.string),
        context.bootstrap.map(\.string),
      ]
    }
    let usable = steps.joined().compactMap(RouteDiscovery.usableRelay).filter { relay in
      !BootstrapRelays.isIndex(relay) && !context.unavailable.contains(relay)
        && (!context.mobileData || context.open.contains(relay))
    }
    return RouteDiscovery.unique(usable)
  }

  /// One wave over `ids` (in order): each note's next relays it was not `asked` on, within the caps. Relays in the
  /// order they were chosen.
  public static func wave(
    _ ids: [EventID], hints: [EventID: NoteHints], context: Context, asked: [EventID: Set<RelayURL>] = [:]
  ) -> [Assignment] {
    let perNote = context.mobileData ? mobileDataRelaysPerNote : relaysPerNote
    var first: [RelayURL: Int] = [:]
    var wanted: [RelayURL: [EventID]] = [:]
    var unique: Set<EventID> = []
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
