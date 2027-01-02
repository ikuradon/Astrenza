import NostrKit
import RelayCore
import RelayPool
import StoreCore
import SyncCore

/// What the sync shows the app (M2b-5c builds the entry, settings and relay diagnostics screens on it): discovery
/// progress and result, the plan, per-relay status, diagnostics and gaps. A value: the shell publishes a new one after
/// each batch of work (`Sync.states()`).
public struct SyncState: Hashable, Sendable {
  public var discovery = DiscoveryState()
  /// The outbox plan, once the home sync started.
  public var plan: PlanSummary?
  public var relays: [RelayURL: RelayDiagnostics] = [:]
  /// The gap rows of the home timeline (UX-3), merged: what relays that answered still have to send
  /// (`SyncMachine.shownGaps`).
  public var gaps: [ClosedRange<Int64>] = []
  /// A timeline of its own (`TimelineSync.states()`): the part of `gaps` that relays reached in this run have to send.
  /// Nil: Home, or a sync that does not tell them apart.
  public var reachedGaps: [ClosedRange<Int64>]?
  /// When the app did not read, oldest first (`SyncMachine.jumps(in:)`): the marker of a gap that began with one stands
  /// above what came before.
  public var jumps: [TimeAway] = []
  /// What the app last filled by itself (`SyncMachine.ownFill`). Nil: nothing yet, as on a metered path.
  public var ownFill: OwnFill?
  /// Followed authors of whom something is missing, also what no marker stands for.
  public var authorsWithGaps = 0
  /// The followed people whose relays are all tried in vain, though the plan still counts on one of them
  /// (`SyncMachine.unanswered`), with what their relay list names, as `PlanSummary.unroutedRelays` has it.
  public var unanswered: [PublicKey: [RelayURL]] = [:]
  /// The missing ranges of each author listed as unreachable (its relays were all down and none connected since): not
  /// gaps while listed; a gap row that leaves because of them says so (`GapReport.unreachable`).
  public var unreachableGaps: [[ClosedRange<Int64>]] = []
  /// Where the home timeline's gaps start, newest over every author the plan routes (`SyncMachine.homeFloor`): the end
  /// of the home timeline shows what the store holds above it without asking the relays. Nil before the home sync
  /// starts and when the plan routes nobody.
  public var homeFloor: Int64?
  /// Notes for relay diagnostics that belong to no one relay (newest last, bounded).
  public var notes: [SyncNote] = []
  /// Why paging is held, while it is.
  public var paused: PauseReason?
  /// Most relays fail at once: the cause is probably our network.
  public var outage = false
  /// Mobile data mode is on (R7). The plan follows with the mobile data budget (`NetworkBudget`).
  public var mobileData = false
  /// Pictures come from the device only until a tap: in mobile data mode, unless the user's preview server hands them
  /// over (`Sync.setMobileData(_:picturesWait:settles:)`). The sync only passes it on, to every list alike.
  public var picturesWait = false
  /// The path is expensive or constrained, or not known yet: older posts load from the relays on a tap only.
  public var meteredPath = true
  /// Relays that want to know who the account is, and are not its own: the user answers each once (`Sync.answerAuth`),
  /// oldest first.
  public var authQuestions: [AuthQuestion] = []
  /// A resume runs (`SyncMachine.isResuming`): pull-to-refresh spins while it does (`Sync.pull()`).
  public var resuming = false
  /// The relays whose newest pages it still waits for (`SyncMachine.resumingRelays`).
  public var resumingRelays: Set<RelayURL> = []
  /// A gap fill runs (`SyncMachine.isFillingGap`): the gap row shows its loading state while it does.
  public var fillingGap = false
  /// What the account wrote that is still on its way, by event id (`Sync.publish`): an event not listed here is done.
  public var outbox: [EventID: OutboxItem] = [:]
  /// What came of the account's posts and of what it broadcast, in earlier runs too: the newest `Delivery.limit`. One
  /// that is in `outbox` again is told there.
  public var deliveries: [EventID: Delivery] = [:]
  /// The timeline of a hashtag or a filter (`TimelineSync.states()`): the relays it is not read from now, and why.
  public var leftOut: [RelayURL: LeftOutReason] = [:]
  /// The timeline of a search: the relays read that send no new posts by themselves. What is new there comes with a pull.
  public var sendsNoNews: Set<RelayURL> = []

  public init() {}

  /// Notes kept at most.
  public static let noteLimit = 50
}

/// Discovery of the read-only account (the entry screen).
public struct DiscoveryState: Hashable, Sendable {
  public enum Phase: Hashable, Sendable {
    case idle
    case running(DiscoveryMachine.Phase)
    case finished
  }

  public var phase = Phase.idle
  /// The relays the running discovery asked so far, those that answered, and how much of it is there.
  public var answers = RelayAnswers()
  /// Set when discovery finished.
  public var account: AccountSummary?
  /// Where the result in use came from (decision 0002, "Launch from the stored discovery snapshot").
  public var source: ResultSource?
  /// When the result in use was found, in Unix seconds.
  public var finishedAt: Int64?
  /// A newer discovery runs in the background while the result in use stays, in this phase (relay diagnostics).
  public var background: DiscoveryMachine.Phase?
  /// Newer results that changed what the home sync reads (follows, routes or own read relays): it moved to each.
  public var changes = 0
  /// Newer results that changed the follows: the home timeline is built again for each. Not one that only adds the
  /// account to its own follows or drops it: Home shows its posts either way.
  public var followsChanges = 0
  /// No relay answered the discovery that finished: nothing is known of the account but what the store has.
  public var isUnanswered = false
  /// Someone's Home: no relay had their follow list yet, so only their own posts show. Or a list no relay had yet.
  public var missesFollowList = false
  /// A list's timeline: what the newest version of the list says; nil while there is none.
  public var list: List?

  public struct List: Hashable, Sendable {
    /// It names nobody everybody can read.
    public var isEmpty: Bool
    /// It has a part only its owner can open, whose people are not shown.
    public var hasPrivatePart: Bool

    public init(isEmpty: Bool, hasPrivatePart: Bool) { (self.isEmpty, self.hasPrivatePart) = (isEmpty, hasPrivatePart) }
  }

  public enum ResultSource: Hashable, Sendable {
    /// The account's stored snapshot, at launch or at a restart.
    case snapshot
    /// A discovery that finished in this run.
    case discovery
  }

  public init() {}
}

/// What the entry screen shows once the account is found: name, avatar and follow count (decision 0002, UX decisions).
public struct AccountSummary: Hashable, Sendable {
  public let publicKey: PublicKey
  /// The display name, else the name, of the newest kind 0.
  public let name: String?
  /// The avatar URL as the profile writes it (not fetched here).
  public let pictureURL: String?
  public let nip05: String?
  public let followCount: Int
  public let ownReadRelays: [RelayURL]
  /// Where others write to the account: its read relays, and without a relay list those Home reads the account from.
  public let inboxRelays: [RelayURL]
  /// How many follows got their route from each source.
  public let routeSources: [RouteSource: Int]

  public init(_ result: DiscoveryResult) {
    publicKey = result.account
    let metadata = result.profile.flatMap(ProfileMetadata.init(event:))
    name = metadata?.shownName
    pictureURL = metadata?.picture
    nip05 = metadata?.nip05
    followCount = result.follows.count
    ownReadRelays = result.ownReadRelays
    inboxRelays = ownReadRelays.isEmpty ? result.routes[result.account]?.relays ?? [] : ownReadRelays
    routeSources = Dictionary(grouping: result.follows.compactMap { result.routes[$0] }, by: \.source)
      .mapValues(\.count)
  }
}

/// The outbox plan for relay diagnostics (S1: the share of follows covered; R8/R9: authors left out, with why).
public struct PlanSummary: Hashable, Sendable {
  public let relays: [RelayURL]
  public let follows: Int
  public let covered: Int
  public let coveredShare: Double
  /// Followed authors without a relay in the plan, by reason (listed, not shown as gaps).
  public let unrouted: [UnroutedReason: [PublicKey]]
  /// The relays these people's lists name, as far as they are usable. None for whoever has no list: the bootstrap
  /// relays they are read from then are a guess.
  public let unroutedRelays: [PublicKey: [RelayURL]]
  /// How many follows got their route from each source.
  public let routeSources: [RouteSource: Int]
  public let mode: ReadMode

  public init(_ plan: OutboxPlan, routes: [PublicKey: AuthorRoute]) {
    relays = plan.relays
    follows = plan.follows.count
    covered = plan.covered
    coveredShare = plan.coveredShare
    unrouted = Dictionary(grouping: plan.unrouted.keys.sorted(), by: { plan.unrouted[$0] ?? .noRoute })
    unroutedRelays = routes.filter { plan.unrouted[$0.key] != nil && $0.value.source != .bootstrap }
      .mapValues(\.relays)
    routeSources = Dictionary(grouping: plan.follows.compactMap { routes[$0] }, by: \.source).mapValues(\.count)
    mode = plan.mode
  }
}

/// One relay as relay diagnostics shows it.
public struct RelayDiagnostics: Hashable, Sendable {
  /// Why the account holds a session there (nil when it holds none).
  public var role: RelayRole?
  public var link: RelayStatus.Link?
  public var authQuestionOpen = false
  /// Followed authors the plan reads from this relay.
  public var authors = 0
  public var liveSince: Int64?
  /// The results of the relay's latest resume, one per resume group (decision 0002, M2b-5b diagnostics line: a resume
  /// reports once per group, up to `resumeGroups` per relay, without the authors named; no one entry is the relay's
  /// result).
  public var resumeResults: [ResumeResult] = []
  /// Ranges that stopped before they completed, newest last (bounded; also per group).
  public var rangeStops: [RangeStopNote] = []
  /// Why the relay cannot serve this account (AUTH without a signer, paid), while it cannot.
  public var cannotServe: String?
  /// Events received from it, and those the store did not write.
  public var events = 0
  public var unstored = 0
  /// NOTICEs, CLOSED reasons and other relay diagnostics, newest last (bounded).
  public var notices: [String] = []
  public var health: ConnectionHealth?
  /// Failed connection attempts and drops since the last healthy connection.
  public var failures = 0
  /// While the relay is degraded for failing again and again (decision 0002): the end of its cooldown, in Unix
  /// seconds. Its authors are read elsewhere meanwhile, or listed as unreachable.
  public var degradedUntil: Int64?
  /// While the relay wants fewer connections: when it is asked again, in Unix seconds. Its people are read elsewhere
  /// meanwhile.
  public var refusedUntil: Int64?
  /// Why nobody connects to it now, and until when, in the shell's time.
  var hold: ConnectionHold?
  /// The session limits refused a session here.
  public var sessionRefused = false
  /// Its NIP-11 document.
  public var information = InformationState.notAsked
  /// The document says that it searches (NIP-50).
  public var searches = false
  /// And that it says how many events it has of something (NIP-45).
  public var counts = false
  /// The document names no payment, no sign-in and no bounds to who writes: it takes anybody for nothing.
  public var isOpenToAll = false

  public init() {}

  public static let listLimit = 16

  public enum InformationState: Hashable, Sendable {
    case notAsked
    case read
    case unreadable
  }
}

/// A range that stopped, and the time range it covered.
public struct RangeStopNote: Hashable, Sendable {
  public let range: ClosedRange<Int64>
  public let stop: RangeStop
}

/// A diagnostics note that belongs to no one relay.
public enum SyncNote: Hashable, Sendable {
  /// A stored coverage shape the store could not decode (decision 0002, M2b-4 review): its coverage was cut as if it
  /// matched every evicted event.
  case undecodableCoverageShape(String)
  /// A store write failed: these events were not stored, and no coverage is recorded over them.
  case storeFailed(RelayURL, events: Int, error: String)
  /// Coverage could not be written or read.
  case coverageStoreFailed(String)
  /// Retention ran: events evicted, coverage entries shrunk, relay records swept.
  case retention(evicted: Int, shrunkCoverage: Int, sweptRelayRecords: Int)
  case retentionFailed(String)
  /// The stored discovery snapshot was not used (discovery ran first), and why.
  case snapshotUnusable(String)
  /// The discovery result could not be saved as the snapshot.
  case snapshotSaveFailed(String)
  /// A background discovery lost a fetch (no socket was left for it, or its session closed under it: the home sync's
  /// sessions come first), or no relay answered it: its result was not used, and the next one runs at the next pull to
  /// refresh or launch.
  case backgroundDiscoveryCutShort
}
