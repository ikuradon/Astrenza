import AstrenzaCore
import NostrKit
import RelayCore

/// A query the shell started (`QueryInput.start`); the shell numbers them, and identical running queries share one.
public struct QueryID: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let raw: Int

  public init(_ raw: Int) {
    self.raw = raw
  }

  public static func < (lhs: QueryID, rhs: QueryID) -> Bool { lhs.raw < rhs.raw }

  public var description: String { "query-\(raw)" }
}

/// What the shell asks of the query pagers (`SyncInput.query`).
public enum QueryInput: Hashable, Sendable {
  /// Starts a query. Its relays come from `QueryPlanner` over `lists` (the stored kind 10002 and kind 3 of its authors)
  /// and the machine's own state (the home plan, the own read relays, the mode, mobile data, the relays open and those
  /// unavailable); on each relay it pages from the top of the newest stretch that `coverage` (the stored coverage of
  /// those relays) lacks down to the query's floor. The shell loads both.
  case start(QueryID, QuerySpec, lists: [Event], coverage: ShapeCoverage)
  /// The last subscriber left: the query's requests are cancelled and nothing more is recorded for it.
  case cancel(QueryID)
}

/// How a query ended (`SyncReport.queryEnded`). What it brought reached the store; this is status only.
public enum QueryEnd: Hashable, Sendable {
  /// Every relay asked has the query's window covered now, or had nothing missing.
  case complete
  /// Some of it may be missing, for these reasons.
  case partial([QueryPartialReason])
}

/// Why a query ended partial.
public enum QueryPartialReason: Hashable, Sendable {
  /// No relay to ask, for the query or for one of its authors.
  case noRelay
  /// A relay's range stopped before it completed: what it fetched is recorded, or nothing (`CoverageRecorder.claim`).
  case stopped(RelayURL, RangeStop)
  /// A query that records no coverage ran out of pages or time on a relay after it fetched something: the relay may have
  /// more from this second down, which another query with that `until` finds.
  case cut(RelayURL, Int64)
  /// A relay's range completed, but an event in it was not stored: its claim was cut above that event.
  case unstored(RelayURL)
  /// The network path was down or the app in the background when it started: nothing was asked.
  case paused(PauseReason)
  /// Mobile data mode limited the relays asked and the page size (R7).
  case mobileData
}

/// The query layer's pagers (decision 0005, section 2), held by `SyncMachine` so they share its sessions' state, its
/// page caps, the one-slot rule, retention and the coverage recorder with the home sync. One range per relay and group
/// of authors, paged by a `RangePager` like the home sync's ranges.
public struct QueryPagers: Hashable, Sendable {
  public internal(set) var queries: [QueryID: RunningQuery] = [:]
  public internal(set) var ranges: [Int: QueryRange] = [:]
  /// Ranges asked for while retention waits or runs: they start when it finished.
  var held: [QueryRangePlan] = []
  var nextRange = 0
  /// Relays queries read before the home sync started, with the floor their coverage gave (`storedCoverage` until
  /// then): the start keeps them loaded, since the store the start reads may already hold those queries' claims.
  var readBeforeStart: Set<RelayURL> = []
  /// When each relay answered a question for the account's own lists (`SyncMachine.withoutRested`).
  var ownListAnswers: [QuerySpec: [RelayURL: Instant]] = [:]

  /// Ranges page or wait for retention.
  public var isEmpty: Bool { ranges.isEmpty && held.isEmpty }

  /// The relays a range pages on or waits for retention to page on: the shell keeps their sessions.
  public var relays: Set<RelayURL> { Set(ranges.values.map(\.relay)).union(held.map(\.relay)) }

  func ranges(of query: QueryID) -> [Int] { ranges.values.filter { $0.query == query }.map(\.id).sorted() }

  func ranges(on relay: RelayURL) -> [Int] { ranges.values.filter { $0.relay == relay }.map(\.id).sorted() }
}

/// A query that runs.
public struct RunningQuery: Hashable, Sendable {
  public let spec: QuerySpec
  /// Why it is partial so far.
  public internal(set) var reasons: [QueryPartialReason] = []
  /// Its ranges are being started: it does not end before the last one started.
  var starting = false
  /// The relays asked beside the planned ones (`QueryPlanner.extras`): the query is complete without them.
  var extras: Set<RelayURL> = []
  /// The relays it asks, and those that answered with their last page.
  var answers = RelayAnswers()
}

/// One relay's range of a query.
public struct QueryRange: Hashable, Sendable {
  public let id: Int
  public let query: QueryID
  public let plan: QueryRangePlan
  public internal(set) var pager: RangePager
  var outstanding: [RequestID: Int] = [:]
  var unstored: [EventID] = []
  var unstoredNewest: Int64?
  var restarts = 0
  var timed = false
  /// Its requests are comparisons and no pages (`RequestOperation.compare`).
  var compares = false
  /// From this second down those left something open (`ChunkEnd.compared`).
  var rest: Int64?

  public var relay: RelayURL { plan.relay }
  public var since: Int64 { plan.since }
  public var until: Int64 { plan.until }
}

/// What one relay's range of a query pages.
public struct QueryRangePlan: Hashable, Sendable {
  public let query: QueryID
  public let relay: RelayURL
  public let filter: Filter
  public let since: Int64
  public internal(set) var until: Int64
  public let pages: Int
  public let pageLimit: Int
  /// The query's `QuerySpec.recordsCoverage`.
  public let recordsCoverage: Bool
  /// The query's `QuerySpec.asksAgain`.
  public let passesFullSeconds: Bool
  /// It asks for what a comparison left open.
  var isRest = false
}
