import AstrenzaCore
import NostrKit
import RelayCore

/// The sync settings. Every number is an input (settings with defaults, decision 0002).
public struct SyncConfig: Hashable, Sendable {
  /// The home kinds: notes, deletion requests and reposts. Filters always name their kinds. Kind 5 is fetched with
  /// the notes so the home timeline sees the deletions of its authors (decision 0002, M2b-6b).
  public var kinds = [1, 5, 6]
  public var pageLimit = 50
  /// Live streams start this long before the synced upper end (decision 0002: 60 s).
  public var liveOverlap: Int64 = 60
  /// The home timeline starts this long before the sync started: a relay with no coverage for its authors resumes down
  /// to there.
  public var initialWindow: Int64 = 6 * 3600
  /// How far before the start an author's gaps may reach: below the window they count from the author's oldest stored
  /// coverage, but not from further back than this (decision 0002, "Gaps after a long absence"). Longer than anyone
  /// stays away: posts missing before the reach would show no gap row.
  public var gapReach: Int64 = 60 * 86_400
  /// Requests of a resume page: the newest page and one more, so the completeness confirmations belong to that page
  /// (S2); a second page with new events stops paging and leaves a gap.
  public var resumePages = 2
  /// Requests a gap fill may send per relay: one count for every piece the fill pages there (decision 0002, "Gap
  /// load").
  public var gapPages = 50
  /// Ranges a relay's resume may page at once: its authors are grouped by where their coverage ends, so a new author
  /// does not make the relay fetch the others again (decision 0002: a resume fetches only the delta). Above this many
  /// groups the oldest merge, down to the oldest bound among them.
  public var resumeGroups = 4
  /// How long a resume range may page before it stops with what it fetched (S2: a resume has a time budget).
  public var resumeTimeLimit = Interval.seconds(30)
  /// How long a relay that is not open keeps its place among those that resume (`budget.resume`).
  public var resumeOpenLimit = Interval.seconds(3)
  /// A relay read for no more people than `fewPeople` connects only once there was a network for this long, when the plan
  /// has more relays than `readAtOnce`: a look at the app between two stations then opens the big ones and not sixty.
  public var steadyAfter = Interval.seconds(10)
  public var fewPeople = 2
  public var readAtOnce = 20
  /// How long a gap fill may page per relay: one limit for every piece it pages there.
  public var gapTimeLimit = Interval.seconds(120)
  /// How long a slice of the home timeline's end may page per relay: the reader waits at the end of the list for it,
  /// and the next slice waits for its slowest relay.
  public var sliceTimeLimit = Interval.seconds(15)
  /// How long a query range may page before it stops with what it fetched.
  public var queryTimeLimit = Interval.seconds(10)
  /// Pages a relay may get after its resume for the seconds before its live stream went out (`pageUpToLive`). On a
  /// one-slot relay each of them makes the stream wait again, so they stop here; what is left stays a gap.
  public var liveFollowUps = 3
  /// New pagers a range may get after the relay's limits changed under it.
  public var limitsRestarts = 3
  public var budget = OutboxBudget()
  /// Consecutive failed connections (attempts or drops since the last healthy connection) after which a relay is
  /// degraded: neither an outbox candidate nor an own read relay until `degradedCooldown` ends (owner decision
  /// 2026-12-08).
  public var degradeAfterFailures = 4
  public var degradedCooldown = Interval.minutes(5)
  /// Replans for degraded relays (and ended cooldowns) wait this long, so relays that fail together are replanned in
  /// one batch.
  public var replanTick = Interval.seconds(1)
  /// How far before a return (a start, or the app coming to the foreground) its automatic backfill reaches (decision
  /// 0002, "Backfill after an absence": a day).
  public var backfillReach: Int64 = 24 * 3600
  /// Events the automatic backfill stores at most for one absence, counted by their time (decision 0002, "Backfill
  /// after an absence": 1,000); 0 turns it off.
  public var backfillPosts = 1000
  public var mobileData = false
  /// Low Data Mode or Low Power Mode is on at the start (`SyncInput.mobileData`).
  public var savesData = false
  public var mode = ReadMode.outbox
  /// Every author has one relay that nobody else writes to and no other stands in for (`FilterMask`): an author's gaps
  /// are what that relay has to send, and one that was not reached makes none (`OwnRelayGaps`).
  public var authorsAreRelays = false
  /// The relays are asked for a search (NIP-50), whose order and whose end are theirs (`SyncMachine+Search`).
  public var isSearch = false
  /// How long after a relay ended the stream of a search it is asked again; each time in a row doubles it.
  public var searchAgain = Interval.minutes(1)
  public var longestSearchAgain = Interval.hours(1)
  /// The account's own posts are read beside those of its follows; not for a list, which may leave its owner out.
  public var readsAccount = true
  /// Relays that are gone are tried once a day (`SyncMachine.knock`): by one of the shell's machines.
  public var knocks = true
  /// The daily look runs (`DailyLook`): in the machine of Home alone.
  public var looks = false
  /// What the machine's request ids start with: two machines on the same sessions never use one id.
  public var requestPrefix = "sync"

  public init() {}
}

/// What the sync starts from: the read-only account's follows and routes (from discovery), its own read relays, the
/// coverage the store holds, and sockets held for something else (the discovery plan, for the socket cap).
public struct SyncSetup: Hashable, Sendable {
  public var account: PublicKey
  public var follows: [PublicKey]
  public var routes: [PublicKey: AuthorRoute]
  public var ownReadRelays: [RelayURL]
  public var coverage: CoverageSnapshot
  public var reservedSockets: Set<RelayURL>
  /// Relays that did not open lately, and where somebody is read of whom only such relays are known.
  public var gone = GoneRelays()
  public var fallback: [RelayURL] = []
  /// What is kept of the daily look, and what it learned.
  public var look = DailyLook.Kept()
  public var learned = LearnedRelays()
  /// Since when the run of the app before this one read, when it was ended while it did (`SyncReport.reading`).
  public var readSince: Int64?
  /// Relays another machine of the shell found not to serve this account, with the reason.
  public var cannotServe: [RelayURL: String] = [:]
  /// A timeline of its own beside Home: the oldest second its list shows at first. What is missing above it is a gap
  /// for every author alike; nil: Home.
  public var shownFrom: Int64?

  public init(
    account: PublicKey, follows: [PublicKey], routes: [PublicKey: AuthorRoute], ownReadRelays: [RelayURL] = [],
    coverage: CoverageSnapshot, reservedSockets: Set<RelayURL> = []
  ) {
    self.account = account
    self.follows = follows
    self.routes = routes
    self.ownReadRelays = ownReadRelays
    self.coverage = coverage
    self.reservedSockets = reservedSockets
  }
}

public enum SyncInput: Hashable, Sendable {
  /// Plans and starts the home sync (a resume of every relay).
  case start(SyncSetup)
  /// A relay session changed.
  case relayStatus(RelayURL, RelayStatus)
  /// The shell closed the relay's session: its last status no longer says anything about the relay. It sends no
  /// command; the shell feeds it while it runs another input's commands.
  case sessionClosed(RelayURL)
  /// Events a request received, in order, after the shell wrote them: `unstored` names those the store did not store
  /// (a failed write, or a rejected event). No coverage is recorded over them.
  case events(RelayURL, RequestID, [Event], unstored: [EventID])
  case finished(RelayURL, RequestID, RequestOutcome)
  /// The session found that the relay cannot serve this account (AUTH without a signer, paid).
  case routeCannotServe(RelayURL, reason: String)
  /// A relay that could not serve this account can again (a signer was added, the user allowed AUTH): its authors are
  /// planned again, and become gaps again until it completes (decision 0002).
  case routeUsable(RelayURL)
  case networkPath(available: Bool)
  /// The network path is metered: expensive (a cellular network, a personal hotspot) or constrained (Low Data Mode).
  /// The automatic backfill runs only on a path known not to be (decision 0002, "Backfill after an absence"); a machine
  /// assumes a metered path until told otherwise.
  case meteredPath(Bool)
  /// The ranges of the gap rows the home timeline shows on screen now: the automatic backfill leaves them to the user.
  case gapsOnScreen([ClosedRange<Int64>])
  case background
  case foreground
  /// The app resumed (S2): every route fetches its newest page.
  case resume
  /// The user asked for the posts of a gap (UX-3), from one of its ends.
  case fillGap(GapFillRequest)
  /// The end of the home timeline asks for a slice of time older than what it shows (decision 0002, "End slices").
  case loadOlder(EndSliceRequest)
  /// The shell took the result of slice `number` (`EndSlices.results`).
  case endSliceTaken(Int)
  /// The shell wrote an interval the machine asked it to record.
  case coverageRecorded(CoverageInterval)
  /// Coverage under this shape and range proved wrong (`CoverageRecorder.withdraw`): it is withdrawn.
  case withdrawCoverage(CoverageInterval)
  /// The shell wants to run retention; the machine answers `runRetention` once no range is paging.
  case requestRetention
  /// Retention ran: shapes the store could not decode, and the coverage after it shrank. `through`: the newest second
  /// an event was deleted from (`.min`: none was); `nil`: not known, so a running stream may have lost some too.
  case retentionFinished(undecodableShapes: [String], coverage: CoverageSnapshot, through: Int64? = nil)
  /// A timer the machine scheduled fired.
  case timer(SyncTimer)
  /// Mobile data mode turned on or off (R7: the network path became constrained or expensive, or the user's setting):
  /// the plan follows, where fewer relays are read then (`OutboxBudget.relays(mobileData:savesData:mode:)`). `savesData`:
  /// Low Data Mode is on.
  case mobileData(Bool, savesData: Bool = false)
  /// The relays another machine of the shell reads now (`SyncSetup.reservedSockets`).
  case othersRead(Set<RelayURL>)
  /// A newer discovery result changed the follows, the routes or the own read relays while the home sync runs: one
  /// replan moves the sync to them (relays it drops stop, relays it adds or whose authors changed resume).
  case routesChanged(SyncRoutes)
  /// Another request of the shell (a background discovery fetch) waits for a subscription slot on the relay (true), or
  /// no longer does (false): while it waits, the live stream yields every slot it holds, as it does for pages.
  case slotWanted(RelayURL, Bool)
  /// The shell closed the relay's session and opened it again (with another role): the requests it held were dropped
  /// with it. The live stream goes out again and the pages that ran end as interrupted.
  case sessionReplaced(RelayURL)
  /// Every chunk of the request's stream answered EOSE since it was last sent, with the NIP-67 hints of those EOSEs (the
  /// pool's `streamServed`).
  case streamServed(RelayURL, RequestID, [EOSEHint] = [])
  /// A chunk of the request's stream stopped being served: closed by the relay (its reason), by a NOTICE (its text), or
  /// with the connection (nil) (the pool's `streamInterrupted`).
  case streamInterrupted(RelayURL, RequestID, RelayReason?)
  /// The relay closed a chunk of the request `rate-limited`; the transport sends it again after the wait (the pool's
  /// `rateLimited`).
  case rateLimited(RelayURL, RequestID, RateLimit)
  /// The relay closed a chunk of the request, which the transport sends again (the pool's `closedAndRetried`).
  case requestClosed(RelayURL, RequestID, RelayReason)
  /// A message from the relay that no other input carries (a pong): its connection was open now.
  case heard(RelayURL)
  /// The query layer (`QueryPagers`).
  case query(QueryInput)
  /// The answer to `SyncCommand.look`.
  case look(DailyLook.Answer)
  /// What the look learned where somebody writes: the plan follows.
  case learned(LearnedRelays)
}

/// Timers of the sync machine, scheduled and cancelled through commands (R1: the machine has no clock).
public enum SyncTimer: Hashable, Sendable {
  /// A range's time limit.
  case range(Int)
  /// The batched replan after relays were degraded or their cooldown ended.
  case replan
  /// The end of a degraded relay's cooldown.
  case degraded(RelayURL)
  /// A relay that wants fewer connections takes the next one.
  case refusing(RelayURL)
  /// The relay was asked to resume and may not have opened yet (`SyncConfig.resumeOpenLimit`).
  case opening(RelayURL)
  /// A query range's time limit.
  case query(Int)
  /// A look at a relay that ended the stream of a search (`SyncMachine+Search`).
  case search(RelayURL)
  /// There was a network for a while (`SyncConfig.steadyAfter`).
  case steady
  /// The app was open long enough for the daily look.
  case look
}

public enum SyncCommand: Hashable, Sendable {
  case submit(RelayURL, RequestSpec)
  case cancel(RelayURL, RequestID)
  /// The shape of a range, recorded before its first page (coverage is looked up through the recorded shapes).
  case recordFilterShape(RelayURL, FilterShape)
  /// A completed interval, after EOSE, never over an event that was not stored.
  case recordCompleted(CoverageInterval)
  /// Cut this range from the stored coverage of every shape of the relay that may hold the interval's events. It only
  /// ever removes coverage.
  case withdrawCoverage(CoverageInterval)
  /// Run retention now. The shell writes every event it received before this command first, and writes none after it
  /// until it sends `retentionFinished`: retention is serialized with paging and ingest (decision 0002, M2b-4 review).
  case runRetention
  case scheduleTimer(SyncTimer, at: Instant)
  case cancelTimer(SyncTimer)
  /// The daily look is about to begin: of which of these people did nothing come since then? The shell answers with
  /// `SyncInput.look`.
  case look(people: [PublicKey], since: Int64)
  case report(SyncReport)
}

/// Why paging is held.
public enum PauseReason: Hashable, Sendable {
  case networkPathDown
  case background
}

/// Why a range stopped before it completed. Everything it fetched stays partial.
public enum RangeStop: Hashable, Sendable {
  case stalled(PagerStall)
  /// Reported instead of leaving its pagers paging.
  case paused(PauseReason)
  case cannotServe
  /// The plan no longer reads these authors from this relay.
  case replanned
  /// The range ran out of time: what it fetched is recorded, the rest is a gap.
  case timeLimit
  /// An automatic load gave way: the backfill (to a gap the user loads, a slice of the end, a pull, a metered path or
  /// mobile data mode) or reached its bound, or a slice of the end not tapped when the path turned costly. What its
  /// pages fetched is recorded, the rest stays a gap.
  case backfillStopped
}

/// What a relay's resume page showed (S2).
public enum ResumeResult: Hashable, Sendable {
  /// Complete down to the previous coverage: no gap.
  case complete
  /// More than one page: the range from the previous coverage to the oldest event fetched is a gap, loaded on demand.
  case gap(ClosedRange<Int64>)
  case incomplete(RangeStop)

  /// The relay answered, whether or not it had more than one page.
  public var isAnswer: Bool {
    if case .incomplete = self { false } else { true }
  }
}

/// For relay diagnostics and the timeline.
public enum SyncReport: Hashable, Sendable {
  case planned(OutboxPlan)
  case live(RelayURL, since: Int64)
  case liveEnded(RelayURL, RequestOutcome)
  case resumed(RelayURL, ResumeResult)
  case rangeStopped(RelayURL, ClosedRange<Int64>, RangeStop)
  /// A completed interval cut because events in it were not stored (`kept` is what was recorded).
  case coverageCut(CoverageInterval, kept: CoverageInterval?, unstored: [EventID])
  /// Live events the store did not write: the relay's open ranges record no coverage over them.
  case liveUnstored(RelayURL, [EventID])
  case paused(PauseReason)
  case routeCannotServe(RelayURL, reason: String)
  /// A stored coverage shape the store could not decode (reported by retention).
  case undecodableCoverageShape(String)
  /// The relays that do not open changed: the shell keeps them for the next start.
  case gone(GoneRelays)
  /// The daily look stopped or ended (`DailyLook.Kept.ended`): the shell keeps it for the next start.
  case looked(DailyLook.Kept, isDone: Bool)
  /// Home reads since then (Unix seconds), or does not (nil: the background, or no network): the shell keeps it for the
  /// next start.
  case reading(since: Int64?)
  /// A relay answered a page of a query, with all that sent their last one so far; before the query's end.
  case queryAnswered(QueryID, RelayAnswers)
  /// A query ended (status only: what it brought reached the store).
  case queryEnded(QueryID, QueryEnd)
  /// What a relay found for a search and the store holds, in the relay's order; before the query's end.
  case queryFound(QueryID, RelayURL, [Event])
}

/// One relay of the plan.
public struct RelaySync: Hashable, Sendable {
  public internal(set) var authors: [PublicKey]
  public internal(set) var live: RequestID?
  public internal(set) var liveSince: Int64?
  /// When the live stream was sent (Unix seconds): what it is sure to bring is what arrives from then on. What it
  /// returns from `liveSince` up to then is only its newest page (the filter's limit).
  public internal(set) var liveSent: Int64?
  /// The REQs the live stream went out as (its filter chunked by the relay's limits).
  var liveREQs = 0
  /// The live stream was cancelled when the connection went away: it is sent again, with a new `since`, when it
  /// returns.
  var liveWanted = false
  /// Where the relay's resume, or the last page after it, pages up to (Unix seconds): the live stream counts from when
  /// it went out, and the seconds between are paged (`pageUpToLive`).
  var pagedUntil: Int64?
  /// Pages for those seconds since the relay's resume started.
  var followUps = 0
  /// A page of the relay's resume, or of the seconds after it, ended without recording coverage up to its upper end:
  /// nothing more is paged up to the stream until the next resume.
  var resumeShort = false
  /// The live stream's authors (the shape its pieces are recorded under).
  var liveAuthors: [PublicKey] = []
  /// Where the stream's current piece of coverage starts (decision 0002, "Live coverage"): set when every chunk of its
  /// send was served, nil while it is not (not served yet, interrupted or voided).
  var pieceStart: Int64?
  /// The stream was served once since it was sent: a later serve is a re-send, at a moment not seen here.
  var liveServedOnce = false
  /// The `created_at` of the events the stream delivered while it was not served (its backlog), newest first, at most a
  /// page limit of them.
  var liveBacklog: [Int64] = []
  /// The newest `created_at` of the stream's events the store did not write.
  var liveUnstoredNewest: Int64?

  init(authors: [PublicKey]) {
    self.authors = authors
  }
}

/// One paged range of one relay.
public struct SyncRange: Hashable, Sendable {
  public enum Purpose: Hashable, Sendable {
    case resume
    case gap
  }

  public let id: Int
  public let relay: RelayURL
  public let purpose: Purpose
  public let authors: [PublicKey]
  public let since: Int64
  public let until: Int64
  public internal(set) var pager: RangePager
  /// The gap fills the range pages for (`SyncMachine.fills`), none for a resume.
  public internal(set) var fills: [Int] = []
  /// The fill's queue of pieces on this relay it pages (`FillQueue`), none for a resume.
  public internal(set) var queue: Int?
  /// Its page budget, and when its time runs out.
  var maxPages = 0
  var deadline = Instant.zero
  /// Page requests in flight, with the pager piece each one serves.
  var outstanding: [RequestID: Int] = [:]
  /// Events of this range the store did not store, and the newest second among them.
  var unstored: [EventID] = []
  var unstoredNewest: Int64?
  var restarts = 0
  /// The range was started and its time limit scheduled.
  var timed = false
  var dropped = DroppedAuthors()
}
