import AstrenzaCore
import NostrKit
import RelayCore

/// Relays that did not open when they were tried while another one did: servers that are switched off stay on people's
/// lists for years, and each took a place and seconds at every start. One that did not open for a day is gone: it is
/// not read any more, but tried once a day (`SyncMachine.knock`), and as good as new once it opens. Kept with the
/// account.
public struct GoneRelays: Hashable, Sendable {
  /// A day, short enough for somebody who opens the app every evening, on some a little earlier than the evening before.
  public static let day: Int64 = 20 * 3600

  /// The first and the last try that failed, in Unix seconds, with none between them that opened.
  public struct Failure: Hashable, Sendable {
    public var since: Int64
    public var tried: Int64
    /// The days on which a try failed. Not the time between the first and the last: while the app stays closed nobody
    /// tries, and the relay may well have been there.
    public var days: Int
    /// When the last of them was counted.
    public var counted: Int64

    /// It takes two tries a day apart: one bad minute of the phone's own network says nothing about a relay.
    var isGone: Bool { tried - since >= GoneRelays.day }

    /// Without a count, which older versions did not keep, no more days are sure than the two that `since` and `tried`
    /// lie on.
    public init(since: Int64, tried: Int64, days: Int? = nil, counted: Int64? = nil) {
      (self.since, self.tried) = (since, tried)
      self.days = days ?? (tried - since >= GoneRelays.day ? 2 : 1)
      self.counted = counted ?? tried
    }
  }

  public private(set) var failures: [RelayURL: Failure]

  public init(failures: [RelayURL: Failure] = [:]) { self.failures = failures }

  public var relays: Set<RelayURL> { Set(failures.filter(\.value.isGone).keys) }

  /// Those not tried for a day, the one that waited longest first. A clock set back makes none wait for longer.
  func due(at unixTime: Int64) -> [RelayURL] {
    failures.filter { $0.value.isGone && !($0.value.tried...($0.value.tried + Self.day - 1)).contains(unixTime) }
      .sorted { ($0.value.tried, $0.key) < ($1.value.tried, $1.key) }.map(\.key)
  }

  mutating func failed(_ relay: RelayURL, at unixTime: Int64) {
    guard let known = failures[relay] else {
      failures[relay] = Failure(since: unixTime, tried: unixTime)
      return
    }
    knocked(relay, at: unixTime)
    if unixTime - known.counted >= Self.day { failures[relay]?.days += 1 }
    // A clock set back lets no day wait for longer.
    if !(0..<Self.day).contains(unixTime - known.counted) { failures[relay]?.counted = unixTime }
  }

  /// It is tried now, and nobody knows yet whether it opens: no day counts for that. Tries within an hour are one: a
  /// relay that is down is tried again and again.
  mutating func knocked(_ relay: RelayURL, at unixTime: Int64) {
    guard var known = failures[relay], !(known.tried..<known.tried + 3600).contains(unixTime) else { return }
    (known.since, known.tried) = (min(known.since, unixTime), unixTime)
    failures[relay] = known
  }

  mutating func opened(_ relay: RelayURL) { failures[relay] = nil }

  /// Forgets the relays nobody names any more.
  mutating func keep(only named: Set<RelayURL>) { failures = failures.filter { named.contains($0.key) } }
}

/// What the machine knows of its relays' reach beside their statuses.
struct RelayReach: Hashable, Sendable {
  var gone = GoneRelays()
  /// Where somebody is read whose relays are all gone (`OutboxRequest.fallback`).
  var fallback: [RelayURL] = []
  /// Low Data Mode is on (`SyncInput.mobileData`).
  var savesData = false
  /// Since when there is a network and the app is in front.
  var heldSince = Instant.zero
  /// Where somebody writes beside the relays they are read from.
  var learned = LearnedRelays()
  /// Relays for a few people that connect once the network held for a while (`SyncConfig.steadyAfter`).
  var late: [RelayURL] = []
  /// When the app did not read, oldest first (`SyncMachine.jumps(in:)`).
  var away: [TimeAway] = []
  /// When a relay last served somebody's stream though it did not send all of their newest posts, in Unix seconds
  /// (`SyncMachine.noteServed`).
  var served: [RelayURL: [PublicKey: Int64]] = [:]
}

extension SyncMachine {
  /// What changes how many relays are read, and which.
  mutating func reachInput(_ input: SyncInput, _ output: inout [SyncCommand]) {
    switch input {
    case .othersRead(let relays): othersRead(relays, &output)
    case .look(let answer): lookAnswer(answer)
    case .learned(let learned): takeLearned(learned, &output)
    default: break
    }
  }

  /// The relays that did not open for a day (relay diagnostics).
  public var gone: Set<RelayURL> { reach.gone.relays }
  /// What is kept of them.
  public var goneRelays: GoneRelays { reach.gone }

  /// The query a relay that is gone is tried with; the shell's own count from 1.
  static let knockID = QueryID(-1)
  private static let peopleAsked = 20

  /// What a try of a connection says. Only while another relay is open: when nothing opens, it is our network.
  mutating func noteTry(
    _ relay: RelayURL, old: RelayStatus?, new: RelayStatus, _ output: inout [SyncCommand]
  ) {
    let before = reach.gone
    if new.link == .open {
      guard old?.link != .open else { return }
      reach.gone.opened(relay)
      // Those that failed before the first one opened failed beside it.
      for (other, status) in statuses where status.link == .waiting && status.failures > 0 { didNotOpen(other) }
    } else if old?.link != .open, new.failures > (old?.failures ?? 0),
      statuses.contains(where: { $0.key != relay && $0.value.link == .open })
    {
      didNotOpen(relay)
    }
    goneChanged(from: before, &output)
  }

  /// Nor when the relay itself said that it wants fewer connections.
  private mutating func didNotOpen(_ relay: RelayURL) {
    guard statuses[relay]?.hold?.reason != .refused else { return }
    reach.gone.failed(relay, at: unixNow)
  }

  private mutating func goneChanged(from before: GoneRelays, _ output: inout [SyncCommand]) {
    guard reach.gone != before else { return }
    output.append(.report(.gone(reach.gone)))
    if reach.gone.relays != before.relays, account != nil { scheduleReplan(&output) }
  }

  /// The relays the follows' lists and the account's own name: of others nothing is kept.
  mutating func forgetUnnamedGone() {
    guard !reach.gone.failures.isEmpty else { return }
    reach.gone.keep(only: Set(routes.values.flatMap(\.relays)).union(ownReadRelays))
  }

  /// Once a day each relay that is gone is tried, one at a time and after everything else: with a question for the last
  /// day of a few of those who name it, which opens the connection. A read relay of the account's own that none of them
  /// names is asked for the account's posts: a question that names nobody would bring anybody's.
  mutating func knock(_ output: inout [SyncCommand]) {
    guard config.knocks, let account, !reach.gone.failures.isEmpty, canPage, isSteady, !isResuming,
      reach.late.isEmpty, queries.queries[Self.knockID] == nil,
      let relay = reach.gone.due(at: unixNow).first(where: { cannotServe[$0] == nil && refusing[$0] == nil })
    else { return }
    let before = reach.gone
    reach.gone.knocked(relay, at: unixNow)
    goneChanged(from: before, &output)
    let named = routes.values.filter { $0.relays.contains(relay) }.map(\.author).sorted().prefix(Self.peopleAsked)
    var spec = QuerySpec(
      authors: named.isEmpty ? [account] : Array(named), kinds: config.kinds, since: unixNow - 86_400, pages: 1,
      recordsCoverage: false)
    spec.relays = [relay]
    queryInput(.start(Self.knockID, spec, lists: [], coverage: ShapeCoverage()), &output)
  }
}
