import AstrenzaCore
import NostrKit
import RelayCore

/// How a by-id lookup ended for each note it asked for.
public struct NoteLookupResult: Hashable, Sendable {
  /// The store holds the note; of an article asked for by the id of an old version, a newer one.
  public var found: Set<PostName>
  /// Every relay asked, in every wave, answered (EOSE) without it, and the store could be read.
  public var notFound: Set<PostName>
  /// Anything else: a relay refused, closed, timed out or went away, the deadline came, no relay could be asked, or
  /// the store failed to write the note or to be read.
  public var failed: Set<PostName>

  public init(found: Set<PostName> = [], notFound: Set<PostName> = [], failed: Set<PostName> = []) {
    self.found = found
    self.notFound = notFound
    self.failed = failed
  }

  /// The store holds these after all.
  public mutating func find(_ names: [PostName]) {
    found.formUnion(names)
    notFound.subtract(names)
    failed.subtract(names)
  }
}

/// One request of a lookup's wave: a fetch on one relay for its notes.
public struct NoteRequest: Hashable, Sendable {
  public let relay: RelayURL
  public let spec: RequestSpec
  public let ids: [PostName]
}

/// The resolvers' by-id reads of quoted and reposted notes (decision 0002, "Resolvers", by-id reads): the waves of
/// each lookup, its requests, and how each note ended. Pure; the sync shell submits the requests on query sessions,
/// feeds back their ends, reads which notes the store holds after each wave, and runs the deadline.
///
/// - A wave asks the notes still missing on the relays `IdPlanner` picks: one request per relay with an `{ids, kinds}` filter
///   and, for the notes whose author a reference names, a `{kinds: [5], authors, #e}` filter for their deletions. Articles
///   named by their address have an `{authors, kinds, #d}` filter and one for their deletions, by `#a`. The second wave asks only the notes the first did not find, on relays not asked yet, after the first ended. Mobile
///   data mode has one wave.
/// - A wave ends when every request of it ended, or at `deadline`, when its requests still running are cancelled: a
///   one-slot relay may keep its only slot for the live stream, which the lookup does not make yield.
/// - Nothing is paged and nothing claims coverage or records a filter shape: a note asked for by id is stored or not.
///   What the relays send goes through the pool's filter check and verification into the store, and reaches the rows
///   only from the store.
public struct NoteLookups: Hashable, Sendable {
  public static let requestPrefix = "note-"
  public static let deadline: Interval = .seconds(8)
  public static let waves = 2

  /// What a lookup does next.
  public enum Wave: Hashable, Sendable {
    /// Send these requests, then end the wave at the deadline at the latest.
    case requests([NoteRequest])
    /// The lookup ended.
    case ended(NoteLookupResult)
  }

  struct Lookup: Hashable, Sendable {
    var ids: [PostName]
    var hints: [PostName: NoteHints]
    var waves = 0
    var maxWaves: Int
    /// Planned as in mobile data mode (R7): open sessions only, fewer relays per note, one wave.
    var mobileData: Bool
    /// The requests of the wave running now.
    var running: Set<RequestID> = []
    /// The relays each note was asked on, every wave.
    var asked: [PostName: Set<RelayURL>] = [:]
    /// Notes a relay asked for did not answer (any end but EOSE), or sent but the store did not write, and all of
    /// them after a store read failed.
    var unanswered: Set<PostName> = []
    /// Notes a relay answered for, whether it had them or not.
    var answered: Set<PostName> = []
    /// The ids that turned out to be old versions of an article: the store keeps only the newest.
    var replaced: Set<PostName> = []
  }

  struct Request: Hashable, Sendable {
    let lookup: Int
    let relay: RelayURL
    let ids: [PostName]
  }

  private(set) var lookups: [Int: Lookup] = [:]
  private var requests: [RequestID: Request] = [:]
  /// The running lookup that asks for each note: another caller asking for it waits for that lookup.
  private var asking: [PostName: Int] = [:]
  private var nextLookup = 0
  private var nextRequest = 0

  public init() {}

  public static func isLookup(_ id: RequestID) -> Bool { id.raw.hasPrefix(requestPrefix) }

  /// The running lookup that asks for `id`.
  public func lookup(asking id: PostName) -> Int? { asking[id] }

  public func isRunning(_ lookup: Int) -> Bool { lookups[lookup] != nil }

  /// The lookups running now.
  public var running: [Int] { lookups.keys.sorted() }

  /// The notes a running lookup asks for, in order.
  public func ids(of lookup: Int) -> [PostName] { lookups[lookup]?.ids ?? [] }

  /// The hints of a running lookup's notes, in the notes' order.
  public func hints(of lookup: Int) -> [NoteHints] {
    guard let lookup = lookups[lookup] else { return [] }
    return lookup.ids.compactMap { lookup.hints[$0] }
  }

  /// The notes of a running lookup whose author is known, and where each was asked for.
  public func asked(by lookup: Int) -> [PostName: NotesAgain.Note] {
    guard let lookup = lookups[lookup] else { return [:] }
    return lookup.hints.filter { lookup.ids.contains($0.key) && $0.value.author != nil }.reduce(into: [:]) {
      $0[$1.key] = NotesAgain.Note(hints: $1.value, asked: lookup.asked[$1.key] ?? [])
    }
  }

  /// The notes of a running lookup whose author is known and for which a relay answered, so for that author's deletion
  /// of them too.
  public func answered(by lookup: Int) -> [PostName: NoteHints] {
    guard let lookup = lookups[lookup] else { return [:] }
    return lookup.hints.filter { lookup.answered.contains($0.key) && $0.value.author != nil }
  }

  /// The running requests on a relay, by id order.
  public func requests(on relay: RelayURL) -> [RequestID] {
    requests.filter { $0.value.relay == relay }.keys.sorted { $0.raw < $1.raw }
  }

  /// Whether a running lookup is planned as in mobile data mode.
  public func mobileData(of lookup: Int) -> Bool { lookups[lookup]?.mobileData ?? false }

  /// The relays with running requests.
  public var relays: Set<RelayURL> { Set(requests.values.map(\.relay)) }

  /// Starts a lookup of `ids` (each once, none asked by a running lookup: see `lookup(asking:)`); its first wave comes
  /// from `nextWave`. `mobileData`: planned as in mobile data mode to its end (one wave; the shell plans each wave
  /// with the lookup's `mobileData(of:)`). `asked`: the relays that did not have them before.
  public mutating func start(
    _ ids: [PostName], hints: [PostName: NoteHints], mobileData: Bool, asked: [PostName: Set<RelayURL>] = [:]
  ) -> Int {
    nextLookup += 1
    var unique: Set<PostName> = []
    let ids = ids.filter { asking[$0] == nil && unique.insert($0).inserted }
    var hints = hints
    // Whoever wrote the reference may have named another author beside the address.
    for case .address(let address) in ids { hints[.address(address), default: NoteHints()].author = address.pubkey }
    lookups[nextLookup] = Lookup(
      ids: ids, hints: hints, maxWaves: mobileData ? 1 : Self.waves, mobileData: mobileData, asked: asked)
    for id in ids { asking[id] = nextLookup }
    return nextLookup
  }

  /// After the start, and after each wave ended: the next wave over the notes the store does not hold (`found`: the
  /// notes of the lookup it holds now), or the lookup's end once every note is found, the waves are used up, or no
  /// relay is left to ask.
  public mutating func nextWave(_ number: Int, found: Set<PostName>, context: IdPlanner.Context) -> Wave {
    guard var lookup = lookups[number] else { return .ended(NoteLookupResult()) }
    let missing = lookup.ids.filter { !found.contains($0) }
    var wave: [IdPlanner.Assignment] = []
    if !missing.isEmpty, lookup.waves < lookup.maxWaves {
      wave = IdPlanner.wave(missing, hints: lookup.hints, context: context, asked: lookup.asked)
    }
    guard !wave.isEmpty else { return .ended(end(number, found: found)) }
    lookup.waves += 1
    var sent: [NoteRequest] = []
    for assignment in wave {
      nextRequest += 1
      let id = RequestID("\(Self.requestPrefix)\(nextRequest)")
      requests[id] = Request(lookup: number, relay: assignment.relay, ids: assignment.ids)
      lookup.running.insert(id)
      for note in assignment.ids { lookup.asked[note, default: []].insert(assignment.relay) }
      sent.append(
        NoteRequest(relay: assignment.relay, spec: Self.spec(id, assignment.ids, lookup.hints), ids: assignment.ids))
    }
    lookups[number] = lookup
    return .requests(sent)
  }

  /// The kinds a lookup asks for: a filter always names its kinds (decision 0002, transport).
  public static let kinds = PostKinds.named

  /// The fetch of `names`: the notes by id, the articles by address, and the deletions of those whose author is known, by
  /// that author. Authors and identifiers of several articles share a filter: what it brings beside them is theirs too.
  static func spec(_ id: RequestID, _ names: [PostName], _ hints: [PostName: NoteHints]) -> RequestSpec {
    var filters: [Filter] = []
    let ids = names.compactMap(\.id)
    if !ids.isEmpty { filters.append(Filter(ids: ids, kinds: kinds, limit: ids.count)) }
    let addresses = names.compactMap(\.address)
    let writers = Set(addresses.map(\.pubkey)).sorted()
    if !addresses.isEmpty {
      filters.append(
        Filter(authors: writers, kinds: [PostKinds.article], tagValues: ["d": addresses.map(\.identifier)]))
    }
    let named = ids.filter { hints[.id($0)]?.author != nil }
    let authors = Set(named.compactMap { hints[.id($0)]?.author }).sorted()
    if !named.isEmpty {
      filters.append(Filter(authors: authors, kinds: [5], tagValues: ["e": named.map(\.hex)]))
    }
    if !addresses.isEmpty {
      filters.append(Filter(authors: writers, kinds: [5], tagValues: ["a": addresses.map(\.description)]))
    }
    return RequestSpec(id: id, mode: .fetch, filters: filters)
  }

  /// A request brought `event`, an article the store holds a newer version of: that is found, and no relay is asked for
  /// it again. Whether this is news.
  public mutating func replaced(_ event: EventID, by id: RequestID) -> Bool {
    guard let request = requests[id], request.ids.contains(.id(event)) else { return false }
    return lookups[request.lookup]?.replaced.insert(.id(event)).inserted ?? false
  }

  /// The ids of a running lookup that a newer version stands for.
  public func replaced(in lookup: Int) -> Set<PostName> { lookups[lookup]?.replaced ?? [] }

  /// A request ended: `answered` when every chunk ended with EOSE. The lookup whose wave ended with it.
  public mutating func finished(_ id: RequestID, answered: Bool) -> Int? {
    guard let request = requests.removeValue(forKey: id), var lookup = lookups[request.lookup] else { return nil }
    lookup.running.remove(id)
    if answered { lookup.answered.formUnion(request.ids) } else { lookup.unanswered.formUnion(request.ids) }
    lookups[request.lookup] = lookup
    return lookup.running.isEmpty ? request.lookup : nil
  }

  /// A request brought notes the store did not write: they count as not answered there, never as not found.
  public mutating func unstored(_ notes: [Event], by id: RequestID) {
    guard let request = requests[id], var lookup = lookups[request.lookup] else { return }
    let names = notes.map { PostName.id($0.id) } + notes.compactMap(\.articleAddress).map(PostName.address)
    lookup.unanswered.formUnion(Set(names).intersection(request.ids))
    lookups[request.lookup] = lookup
  }

  /// A store read for the lookup failed: which of its notes the store holds is not known, so none of them ends not
  /// found.
  public mutating func storeUnread(_ number: Int) {
    guard var lookup = lookups[number] else { return }
    lookup.unanswered.formUnion(lookup.ids)
    lookups[number] = lookup
  }

  /// The wave of a lookup reached its deadline: its requests still running count as not answered, and are returned to
  /// cancel (by id order). The wave has ended; `nextWave` goes on.
  public mutating func expire(_ number: Int) -> [(relay: RelayURL, id: RequestID)] {
    guard var lookup = lookups[number] else { return [] }
    let running = lookup.running.sorted { $0.raw < $1.raw }
    lookup.running = []
    var cancelled: [(relay: RelayURL, id: RequestID)] = []
    for id in running {
      guard let request = requests.removeValue(forKey: id) else { continue }
      lookup.unanswered.formUnion(request.ids)
      cancelled.append((request.relay, id))
    }
    lookups[number] = lookup
    return cancelled
  }

  /// Whether a wave of the lookup has requests running.
  public func waveRunning(_ number: Int) -> Bool { !(lookups[number]?.running.isEmpty ?? true) }

  /// The lookup ends: a note the store holds is found; one asked on at least one relay, every one of which answered,
  /// with the store's writes and reads for it all done, is not found; the rest failed.
  private mutating func end(_ number: Int, found: Set<PostName>) -> NoteLookupResult {
    guard let lookup = lookups.removeValue(forKey: number) else { return NoteLookupResult() }
    var result = NoteLookupResult()
    for id in lookup.ids {
      if asking[id] == number { asking[id] = nil }
      if found.contains(id) {
        result.found.insert(id)
      } else if !(lookup.asked[id] ?? []).isEmpty, !lookup.unanswered.contains(id) {
        result.notFound.insert(id)
      } else {
        result.failed.insert(id)
      }
    }
    return result
  }

  /// Every lookup ends (the shell stopped): their requests are forgotten. Request numbers go on, so a late end of a
  /// forgotten request never matches a new one.
  public mutating func removeAll() {
    lookups = [:]
    requests = [:]
    asking = [:]
  }
}
