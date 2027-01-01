import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

/// The sync shell of one account (decision 0002, R1; plan 3, 4.1, 5.2, 5.7): it runs the discovery machine and
/// the sync machine over a `RelayPool` it owns and the GRDB store, with the environment's clocks and timers. It holds no
/// policy; every decision is the machines'. It feeds them, in arrival order, the pool's session statuses, events, ends
/// and AUTH outcomes, the app's lifecycle and network path, their timers and the store's results, and executes their
/// commands.
///
/// The shell rules of decision 0002 (M2b-3, M2b-4 and M2b-5 lines):
/// - One input at a time: inputs queue, and the commands of one input run in order before the next input is fed, also
///   across the awaits of pool calls.
/// - Retention is serialized with paging (the sync machine answers `runRetention` only when no range pages, and starts
///   none until `retentionFinished`) and with ingest (eviction with the coverage read back in its transaction, then
///   the bounded `event_seen` sweep, are calls of the store writer, which also writes the pool's events). The read back
///   reaches the machine as soon as the eviction call returns, before any other input.
/// - Coverage is recorded only by the machine's `recordCompleted`. Events the store did not write (`storeFailed`, which
///   names the batch) are passed as `unstored` with their request, so no coverage covers them.
/// - The socket cap and the relay budget are the pool's session limits, set from the same settings the planner uses.
/// - `follow(lifecycle:)` subscribes before it reads the snapshot.
/// - `event_seen` (which relay sent an event) is read only as a by-id hint (the relays that sent the event referencing a
///   note looked up by id), never as proof that a relay holds an event.
/// - A coverage shape the store cannot decode is listed in the diagnostics notes.
/// - `.resumed` and `.rangeStopped` come per resume group and are kept as lists per relay, never as one result.
/// - A relay that could not serve the account is fed back as `routeUsable` when it can again (it authenticated, the
///   user allowed AUTH there, the account got a signer, or `routeUsable(_:)` is called when a route changed).
/// - The sync machine exists from the start of the shell: queries (`query(_:)`) run before the home sync starts, and
///   `startHome()` starts the same machine. A query stream subscribes to the store before it reads its local result.
///   Queries take sockets only within the cap left after the home plan, and their sessions close when no query uses
///   them (`Sync+Queries`).
/// - By-id lookups of quoted and reposted notes (`lookUpNotes`) use query sessions and never reach the sync machine:
///   nothing is paged, and no filter shape or coverage is recorded for them (`Sync+Notes`).
/// - A timeline in Home's place whose posts are not Home's has a machine of its own over the same sessions, store and
///   queue (`Sync+Side`).
/// - What the account wrote is stored first and sent by the outbox machine, on open sessions or on temporary ones as
///   queries open them (`Sync+Outbox`).
public actor Sync {
  enum Work: Sendable {
    case pool([PoolEvent])
    case sync(SyncInput)
    case side(SideWork)
    case discovery(DiscoveryMachine.Input)
    case timer(TimerKey, TimerToken)
    case discoveryStep(DiscoveryStep)
    case startHome(discoversLater: Bool)
    /// The `event_seen` sweep of the retention slot that evicted this much, after the machine took the coverage.
    case sweep(evicted: Int, shrunkCoverage: Int)
    case query(QueryWork)
    case notes(NoteWork)
    case outbox(OutboxWork.Item)
    case indexes(IndexWork)
  }

  /// A step of the shell's discovery run.
  enum DiscoveryStep: Sendable {
    case start
    /// Takes the stored discovery snapshot as the result, or runs discovery when there is no usable one.
    case launch
    /// Pull to refresh: a background discovery when the last one finished long enough ago.
    case ifDue
    /// The same for the person whose Home a timeline shows.
    case personIfDue
    /// Discovery fetches that waited for a socket go out (a session closed under others).
    case placeWaiting
    /// Home shows: the background discovery that waited for it may start.
    case homeOpened
  }

  public let account: PublicKey
  public private(set) var settings: SyncSettings
  let environment: SyncEnvironment
  let pool: RelayPool
  let writer: StoreWriter
  /// Which relays may be read (`Sync+Reads`).
  let readGate: ReadGate
  var store: GRDBStore { environment.store }
  var timers: HostedTimerDriver<TimerKey>

  /// Created with the shell, so queries run before the home sync starts (`.start` makes it the home sync); `nil` after
  /// `stop()`.
  var machine: SyncMachine?
  /// The timeline shown in Home's place whose posts are not Home's (`Sync+Side`).
  var side: SideSync?
  var sides = SideNumbers()
  var discovery: DiscoveryMachine?
  /// Whom the discovery running now is for, when it is not the account (`TimelineSubject.home`).
  var discoveryPerson: PublicKey?
  /// The result the home sync reads: the stored snapshot's, or the last discovery's.
  public internal(set) var discoveryResult: DiscoveryResult?
  /// The discovery running now runs in the background: a result is in use, and stays until it finished.
  var discoveryInBackground = false
  /// A background discovery waits to start: for the home sync's start, or for the foreground and a network path after
  /// the background or a lost path cut one short.
  var backgroundDiscoveryPending = false
  /// It also waits for `homeOpened()`.
  var homeOpens = false
  /// The running background discovery lost a fetch (no socket, or its session closed under it): its result is not
  /// used.
  var discoveryCutShort = false
  /// When the last discovery whose result was used finished in this run (pull to refresh's rule); a background run
  /// cut short does not count, nor one whose relays were silent.
  var lastDiscoveryFinish: Instant?
  /// The last request number a discovery used: the next one numbers its requests after it.
  var discoveryRequests = 0
  /// Discovery fetches sent and not ended, with their relay.
  var discoveryFetches: [RequestID: RelayURL] = [:]
  /// Discovery fetches waiting for a socket, in order.
  var waitingDiscovery: [(relay: RelayURL, spec: RequestSpec)] = []
  /// The home sync's relays told that a discovery fetch wants a subscription slot there.
  var slotsWanted: Set<RelayURL> = []
  /// Sessions a swap left with another role than the plan gives them, to open again once no discovery fetch runs there.
  var pendingReroles: Set<RelayURL> = []
  /// The network as the number of relays follows it.
  var budget = NetworkBudget()
  /// Sessions this shell opened, by relay, with their role.
  var sessions: [RelayURL: RelayRole] = [:]
  /// Ids of events whose store write failed in the pool output batch being handled. The pool reports a batch's
  /// `storeFailed` and the `events` of the requests that brought those events in one output call (all failures first),
  /// so the set is cleared after each batch.
  var unstored: Set<EventID> = []
  /// The user's AUTH answers by relay, once read from the store (`Sync+Auth`).
  var authAnswers: [RelayURL: AuthAnswer]?
  var retention = RetentionWork()
  /// The app's lifecycle and network path as last handled. A new sync machine assumes the foreground and a path, so
  /// the shell feeds it these before it starts (the app follows both from before discovery ends).
  var foreground = true
  var pathAvailable = true
  /// The app was left a moment ago: its connections stay, and what waits to be sent goes out over them.
  var isLeaving = false
  var keepsConnections: Bool { foreground || isLeaving }
  /// The path is metered (assumed until a path says otherwise), and the gap rows on screen, as last handled.
  var meteredPath = true
  var gapsOnScreen: [ClosedRange<Int64>] = []

  public internal(set) var state = SyncState()
  var subscribers: [Int: AsyncStream<SyncState>.Continuation] = [:]
  var nextSubscriber = 0

  var inbox: [Work] = []
  var pumping = false
  var performed = 0
  var idleWaiters: [CheckedContinuation<Void, Never>] = []
  /// The calls that wait for the home sync, and those waiting now.
  var calls = SyncCalls()
  var refreshWaiters: [CheckedContinuation<Void, Never>] = []
  var tasks: [Int: Task<Void, Never>] = [:]
  var taskNumber = 0
  /// The resolvers' kind 0 lookups (`lookUpProfiles`), and the calls waiting for theirs to end, by lookup.
  var profileLookups = ProfileLookups()
  var profileWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
  /// The second question about people (`Sync+Indexes`).
  var indexes = IndexQuestions()
  /// The by-id lookups (`lookUpNotes`): their waves, the calls waiting for each lookup's end, the calls that will read
  /// it, and the ends not read yet.
  var noteLookups = NoteLookups()
  var noteWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
  var noteReaders: [Int: Int] = [:]
  var noteResults: [Int: NoteLookupResult] = [:]
  #if DEBUG
    /// Tests: a broken by-id rule (`NoteLookupMutant`).
    var noteLookupMutant: NoteLookupMutant?
  #endif
  /// The query streams, their fetches, requests and sessions (`query(_:)`).
  var queryStreams = QueryStreams()
  /// Tests: awaited between a query stream's subscription to the store and its local read.
  var beforeQueryRead: (@Sendable () async -> Void)?
  /// Tests: called just before each read of a by-id lookup's notes from the store, with no suspension in between.
  var beforeNoteRead: (@Sendable (NoteRead) -> Void)?
  /// What the account wrote and is still on its way, and what the shell keeps for it (`publish(_:)`).
  var outbox = OutboxMachine()
  var outboxWork = OutboxWork()
  var nip05Queue: [PublicKey] = []
  var nip05Running = 0
  /// Set by `stop()`: no input is handled, no command runs, no lookup starts and no session opens after it.
  var stopped = false
  /// Sync machine command lists being run (tests: the retention slot runs outside every one).
  var commandLists = 0
  /// Tests: awaited after a session open, before the pool is asked whether it kept the session.
  var beforeSessionCheck: (@Sendable () async -> Void)?
  /// Tests: awaited after the pool closed a session the shell closed.
  var afterSessionClose: (@Sendable () async -> Void)?
  /// The last path or lifecycle change asked for: the next one starts when it has ended (`Sync+Lifecycle`).
  var lastLifecycleChange: Task<Void, Never>?
  /// Path and lifecycle changes asked for so far (tests).
  var lifecycleChangesAsked = 0
  /// Tests: awaited between the two steps of a path or lifecycle change.
  var betweenLifecycleSteps: (@Sendable () async -> Void)?

  /// Adjusts the sync machine's configuration beyond the settings (tests: smaller pages and window).
  let adjustConfig: @Sendable (inout SyncConfig) -> Void

  /// `seed` seeds the backoff jitter of the pool's sessions.
  public init(account: PublicKey, settings: SyncSettings, environment: SyncEnvironment, seed: UInt64 = 1) {
    self.init(account: account, settings: settings, environment: environment, seed: seed) { _ in }
  }

  init(
    account: PublicKey, settings: SyncSettings, environment: SyncEnvironment, seed: UInt64,
    adjustConfig: @escaping @Sendable (inout SyncConfig) -> Void
  ) {
    self.account = account
    self.settings = settings
    self.adjustConfig = adjustConfig
    (state.mobileData, state.picturesWait) = (settings.mobileData, settings.mobileData)
    (budget.isMobile, budget.savesPower) = (settings.mobileData, environment.savesPower())
    self.environment = environment
    writer = StoreWriter(store: environment.store)
    var syncConfig = settings.syncConfig
    syncConfig.savesData = budget.savesPower
    adjustConfig(&syncConfig)
    machine = SyncMachine(config: syncConfig)
    var configuration = RelayPoolConfiguration(seed: seed)
    configuration.sessionLimits = Self.sessionLimits(
      settings, isMobile: settings.mobileData, savesData: budget.savesPower)
    configuration.connections = Self.indexConnections(settings, like: configuration.connection)
    let output = PoolOutputForwarder()
    let readGate = ReadGate(ReadRule(mode: syncConfig.mode, account: account))
    self.readGate = readGate
    var poolEnvironment = RelayPoolEnvironment(
      transport: environment.transport, informationFetcher: environment.informationFetcher,
      timerHost: environment.timerHost, monotonicClock: environment.monotonicClock,
      wallClock: environment.wallClock, output: output, eventStore: writer,
      learnedLimits: environment.learnedLimits ?? StoredLearnedLimits(store: environment.store))
    (poolEnvironment.meter, poolEnvironment.ledger) = (environment.meter, environment.ledger)
    poolEnvironment.mayRead = { readGate.rule.allows($1, on: $0) }
    pool = RelayPool(configuration: configuration, environment: poolEnvironment)
    let forwarder = WakeForwarder<TimerKey>()
    timers = HostedTimerDriver(host: environment.timerHost, clock: environment.monotonicClock) {
      await forwarder.wake($0, $1)
    }
    forwarder.connect { [weak self] key, token in await self?.enqueue(.timer(key, token)) }
    output.connect { [weak self] events in await self?.enqueue(.pool(events)) }
  }

  // MARK: - App API

  /// Runs discovery for the account on the bootstrap relays of the settings (the entry screen). Progress and the
  /// result are in `state.discovery`.
  public func discover() async {
    await enqueue(.discoveryStep(.start))
  }

  /// The account screen's start (decision 0002, "Launch from the stored discovery snapshot"): the stored snapshot
  /// becomes the result at once, so the home sync can start before any relay answered, and discovery runs again in the
  /// background once it started (`startHome`). Without a usable snapshot, discovery runs first (`discover()`).
  public func launch() async {
    await enqueue(.discoveryStep(.launch))
  }

  /// Stops for good: drops the queued inputs and NIP-05 lookups, cancels the timers and running lookups, closes every
  /// session, ends the machines and every query stream. Inputs, commands still running and the pool's late output are
  /// ignored after it.
  public func stop() async {
    guard !stopped else { return }
    stopped = true
    inbox = []
    nip05Queue = []
    for key in timers.pendingKeys { timers.cancel(key) }
    for task in tasks.values { task.cancel() }
    machine = nil
    dropSide()
    discovery = nil
    discoveryFetches = [:]
    waitingDiscovery = []
    slotsWanted = []
    pendingReroles = []
    backgroundDiscoveryPending = false
    let open = sessions.keys.sorted()
    sessions = [:]
    wakeProfileWaiters()
    wakeIndexCalls()
    endCleanUps()
    wakeNoteWaiters()
    wakeOutboxCalls()
    endCounts()
    queryStreams = QueryStreams()
    for relay in open { await pool.closeSession(key(relay)) }
    await writer.finishQueryFeeds()
    wakeRefreshWaiters()
  }

  // MARK: - Quiescence

  /// Returns when the work started so far has settled: the pool's output is in, every queued input was handled and
  /// every NIP-05 lookup answered (tests: quiescence is explicit, decision 0002).
  public func drain() async {
    while true {
      let before = performed
      await pool.drain()
      await waitUntilIdle()
      while let task = tasks.values.first { await task.value }
      await waitUntilIdle()
      if performed == before, inbox.isEmpty, tasks.isEmpty { return }
    }
  }

  private func waitUntilIdle() async {
    guard pumping || !inbox.isEmpty else { return }
    await withCheckedContinuation { idleWaiters.append($0) }
  }
}

// The input queue.
extension Sync {
  /// Queues work and, unless a pump runs, handles everything queued in order. A caller that started the pump returns
  /// when the queue is empty; others return at once.
  func enqueue(_ work: Work) async {
    guard !stopped else { return }
    inbox.append(work)
    await pump()
  }

  /// Handles everything queued in order, unless a pump runs already. After `stop()` it handles nothing but still wakes
  /// the `drain()` callers that waited for the work queued before it.
  func pump() async {
    guard !pumping else { return }
    pumping = true
    while !stopped, !inbox.isEmpty {
      let next = inbox.removeFirst()
      performed += 1
      await perform(next)
    }
    if stopped { inbox = [] }
    pumping = false
    publish()
    let waiters = idleWaiters
    idleWaiters = []
    for waiter in waiters { waiter.resume() }
  }

  private func perform(_ work: Work) async {
    switch work {
    case .pool(let events): await poolEvents(events)
    case .sync(let input): await performSync(input)
    case .discovery(let input): await feedDiscovery(input)
    case .timer(let key, let token): await fired(key, token: token)
    case .discoveryStep(let step): await perform(step)
    case .startHome(let discoversLater): await beginHome(discoversLater: discoversLater)
    case .sweep(let evicted, let shrunk): await sweep(evicted: evicted, shrunkCoverage: shrunk)
    case .query, .notes, .outbox, .side, .indexes: await performPart(work)
    }
  }

  /// The work of the parts beside the home sync and discovery.
  private func performPart(_ work: Work) async {
    switch work {
    case .query(let work): await perform(work)
    case .notes(let work): await perform(work)
    case .outbox(let work): await perform(work)
    case .side(let work): await perform(work)
    case .indexes(let work): await perform(work)
    default: break
    }
  }

  /// A sync input: fed to the machine, and counted for the call that waits for it.
  private func performSync(_ input: SyncInput) async {
    remember(input)
    // The background or a lost path ends a background discovery before the pool closes its sockets; it runs again
    // once the app is back with a path.
    if discoveryInBackground, !foreground || !pathAvailable { await interruptBackgroundDiscovery() }
    let fills = machine?.fills
    await feedSync(input)
    await outboxFollows(input)
    await startPendingDiscovery()
    await indexesFollow(input)
    calls.noteHandled(input, fillsBefore: fills, by: machine)
  }

  /// Runs `body` as a tracked task, so `drain()` can wait for it.
  func track(_ body: @escaping @Sendable () async -> Void) {
    taskNumber += 1
    let number = taskNumber
    tasks[number] = Task { [weak self] in
      await body()
      await self?.taskEnded(number)
    }
  }

  private func taskEnded(_ number: Int) {
    tasks[number] = nil
  }

  var now: Instant { environment.monotonicClock.now }
  var unixNow: Int64 { environment.wallClock.unixSeconds }

  func key(_ relay: RelayURL) -> SessionKey { SessionKey(relay: relay, account: account) }
}
