import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

/// The sync shell of one read-only account (decision 0002, R1; plan 3, 4.1, 5.2, 5.7): it runs the discovery machine and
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
/// - `event_seen` (which relay sent an event) is never read: it is a hint, not proof.
/// - A coverage shape the store cannot decode is listed in the diagnostics notes.
/// - `.resumed` and `.rangeStopped` come per resume group and are kept as lists per relay, never as one result.
/// - A relay that could not serve the account is fed back as `routeUsable` when it can again (it authenticated, the
///   user allowed AUTH there, or `routeUsable(_:)` is called when a route changed).
public actor Sync {
  enum Work: Sendable {
    case pool([PoolEvent])
    case sync(SyncInput)
    case discovery(DiscoveryMachine.Input)
    case timer(TimerKey, TimerToken)
    case startDiscovery
    case startHome
    /// The `event_seen` sweep of the retention slot that evicted this much, after the machine took the coverage.
    case sweep(evicted: Int, shrunkCoverage: Int)
  }

  enum TimerKey: Hashable, Sendable {
    case sync(SyncTimer)
    case discovery
  }

  public let account: PublicKey
  public private(set) var settings: SyncSettings
  let environment: SyncEnvironment
  let pool: RelayPool
  let writer: StoreWriter
  var store: GRDBStore { environment.store }
  var timers: HostedTimerDriver<TimerKey>

  var machine: SyncMachine?
  var discovery: DiscoveryMachine?
  public internal(set) var discoveryResult: DiscoveryResult?
  /// Sessions this shell opened, by relay, with their role.
  var sessions: [RelayURL: RelayRole] = [:]
  /// Ids of events whose store write failed in the pool output batch being handled. The pool reports a batch's
  /// `storeFailed` and the `events` of the requests that brought those events in one output call (all failures first),
  /// so the set is cleared after each batch.
  var unstored: Set<EventID> = []
  var retentionPolicy: RetentionPolicy?
  /// The machine asked for retention in the input being handled: it runs once that input's commands ran.
  var retentionDue = false
  /// The app's lifecycle and network path as last handled. A new sync machine assumes the foreground and a path, so
  /// the shell feeds it these before it starts (the app follows both from before discovery ends).
  var foreground = true
  var pathAvailable = true

  public internal(set) var state = SyncState()
  var subscribers: [Int: AsyncStream<SyncState>.Continuation] = [:]
  var nextSubscriber = 0

  var inbox: [Work] = []
  var pumping = false
  var performed = 0
  var idleWaiters: [CheckedContinuation<Void, Never>] = []
  var tasks: [Int: Task<Void, Never>] = [:]
  var taskNumber = 0
  var nip05Queue: [PublicKey] = []
  var nip05Running = 0
  /// Set by `stop()`: no input is handled, no command runs, no lookup starts and no session opens after it.
  var stopped = false
  /// Sync machine command lists being run (tests: the retention slot runs outside every one).
  var commandLists = 0
  /// Tests: awaited after a session open, before the pool is asked whether it kept the session.
  var beforeSessionCheck: (@Sendable () async -> Void)?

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
    state.mobileData = settings.mobileData
    self.environment = environment
    writer = StoreWriter(store: environment.store)
    var configuration = RelayPoolConfiguration(seed: seed)
    configuration.sessionLimits = Self.sessionLimits(settings)
    let output = PoolOutputForwarder()
    pool = RelayPool(
      configuration: configuration,
      environment: RelayPoolEnvironment(
        transport: environment.transport, informationFetcher: environment.informationFetcher,
        timerHost: environment.timerHost, monotonicClock: environment.monotonicClock,
        wallClock: environment.wallClock, output: output, eventStore: writer,
        learnedLimits: environment.learnedLimits ?? StoredLearnedLimits(store: environment.store)))
    let forwarder = WakeForwarder<TimerKey>()
    timers = HostedTimerDriver(host: environment.timerHost, clock: environment.monotonicClock) {
      await forwarder.wake($0, $1)
    }
    forwarder.connect { [weak self] key, token in await self?.enqueue(.timer(key, token)) }
    output.connect { [weak self] events in await self?.enqueue(.pool(events)) }
  }

  /// The socket cap and the relay budget of the settings, enforced by the pool together.
  static func sessionLimits(_ settings: SyncSettings) -> SessionLimits {
    sessionLimits(settings, mobileData: settings.mobileData)
  }

  static func sessionLimits(_ settings: SyncSettings, mobileData: Bool) -> SessionLimits {
    SessionLimits(
      socketCap: settings.socketCap, relayBudget: mobileData ? settings.mobileDataBudget : settings.outboxBudget)
  }

  // MARK: - App API

  /// Runs discovery for the account on the bootstrap relays of the settings (the entry screen). Progress and the
  /// result are in `state.discovery`.
  public func discover() async {
    await enqueue(.startDiscovery)
  }

  /// Starts the home sync from the discovery result. Does nothing before discovery finished.
  public func startHome() async {
    await enqueue(.startHome)
  }

  /// The app entered the foreground (true) or the background (false).
  public func setForeground(_ value: Bool) async {
    await pool.setForeground(value)
    await enqueue(.sync(value ? .foreground : .background))
  }

  public func setNetworkPath(_ status: NetworkPathStatus) async {
    await pool.setNetworkPath(status)
    await enqueue(.sync(.networkPath(available: status.available)))
  }

  /// Pull-to-refresh: every route fetches its newest page (S2).
  public func resume() async {
    await enqueue(.sync(.resume))
  }

  /// The user tapped a gap row (UX-3).
  public func fillGap(_ range: ClosedRange<Int64>) async {
    await enqueue(.sync(.fillGap(range)))
  }

  /// Asks for a retention pass with this policy: it runs once no range is paging.
  public func requestRetention(_ policy: RetentionPolicy) async {
    retentionPolicy = policy
    await enqueue(.sync(.requestRetention))
  }

  /// A relay that could not serve the account can again (a changed route, a signer added): it is planned again.
  public func routeUsable(_ relay: RelayURL) async {
    await enqueue(.sync(.routeUsable(relay)))
  }

  /// Stops for good: drops the queued inputs and NIP-05 lookups, cancels the timers and running lookups, closes every
  /// session and ends the machines. Inputs, commands still running and the pool's late output are ignored after it.
  public func stop() async {
    guard !stopped else { return }
    stopped = true
    inbox = []
    nip05Queue = []
    for key in timers.pendingKeys { timers.cancel(key) }
    for task in tasks.values { task.cancel() }
    machine = nil
    discovery = nil
    let open = sessions.keys.sorted()
    sessions = [:]
    for relay in open { await pool.closeSession(key(relay)) }
  }

  // MARK: - Observing

  /// The current state, then every new one.
  public func states() -> AsyncStream<SyncState> {
    let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self, bufferingPolicy: .bufferingNewest(1))
    nextSubscriber += 1
    let number = nextSubscriber
    subscribers[number] = continuation
    continuation.yield(state)
    continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(number) } }
    return stream
  }

  private func unsubscribe(_ number: Int) {
    subscribers[number] = nil
  }

  func publish() {
    if let machine {
      let report = Self.gaps(machine, unixNow: unixNow)
      state.gaps = report.rows
      state.authorsWithGaps = report.missing.count
      showDegraded(machine)
    }
    for continuation in subscribers.values { continuation.yield(state) }
  }

  /// The gaps from where the timeline starts to now. Coverage is recorded by pages only, never by a live stream, so the
  /// time since a relay's last resume counts as covered for its authors while its live stream runs on an open
  /// connection (from the stream's `since`); a relay that is down keeps that time as a gap until it resumes.
  static func gaps(_ machine: SyncMachine, unixNow: Int64) -> GapReport {
    var coverage = machine.coverage
    for (relay, state) in machine.relays where state.live != nil && machine.statuses[relay]?.link == .open {
      guard let since = state.liveSince, since <= unixNow, !state.authors.isEmpty else { continue }
      let shape = Filter(authors: state.authors, kinds: machine.config.kinds).shape
      coverage.record(CoverageInterval(relay: relay, shape: shape, since: since, until: unixNow))
    }
    let window = machine.windowStart...max(machine.windowStart, unixNow)
    return GapReport.compute(plan: machine.plan, routes: machine.routes, coverage: coverage, window: window)
  }

  // MARK: - Lifecycle and path sources

  /// Follows the app's lifecycle until the returned task is cancelled. It subscribes first, then reads the snapshot and
  /// applies it, then applies only the changes numbered after the snapshot (decision 0002, M2b-5 shell line: the
  /// production caller subscribes before reading the snapshot).
  public func follow(lifecycle source: some ApplicationLifecycleSource) async -> Task<Void, Never> {
    let subscription = source.subscribe()
    let snapshot = await subscription.snapshot()
    await setForeground(snapshot.isForeground)
    return Task { [weak self] in
      for await change in subscription.changes where change.number > snapshot.after {
        await self?.setForeground(change.isForeground)
      }
    }
  }

  /// Follows a network path source until the returned task is cancelled.
  public func follow(paths source: some NetworkPathSource) -> Task<Void, Never> {
    let statuses = source.statuses()
    return Task { [weak self] in
      for await status in statuses { await self?.setNetworkPath(status) }
    }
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

  // MARK: - The input queue

  /// Queues work and, unless a pump runs, handles everything queued in order. A caller that started the pump returns
  /// when the queue is empty; others return at once.
  func enqueue(_ work: Work) async {
    guard !stopped else { return }
    inbox.append(work)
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
    case .pool(let events):
      for event in events { await poolEvent(event) }
      unstored = []
    case .sync(let input):
      remember(input)
      await feedSync(input)
    case .discovery(let input): await feedDiscovery(input)
    case .timer(let key, let token): await fired(key, token: token)
    case .startDiscovery: await beginDiscovery()
    case .startHome: await beginHome()
    case .sweep(let evicted, let shrunk): await sweep(evicted: evicted, shrunkCoverage: shrunk)
    }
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

  func note(_ note: SyncNote) {
    state.notes.append(note)
    if state.notes.count > SyncState.noteLimit { state.notes.removeFirst(state.notes.count - SyncState.noteLimit) }
  }

  func updateRelay(_ relay: RelayURL, _ change: (inout RelayDiagnostics) -> Void) {
    change(&state.relays[relay, default: RelayDiagnostics()])
  }
}

// Timers, and the sessions the shell opened.
extension Sync {
  /// A timer's wake-up, fed only when it is still the pending timer of its key (a stale one is dropped).
  func fired(_ key: TimerKey, token: TimerToken) async {
    guard timers.fire(key, token: token) else { return }
    switch key {
    case .sync(let timer): await feedSync(.timer(timer))
    case .discovery: await feedDiscovery(.timer)
    }
  }

  /// The session of the relay, opened with the role when there is none. False when the pool's session limits refused
  /// it, and after `stop()`.
  func ensureSession(_ relay: RelayURL, role: RelayRole) async -> Bool {
    guard !stopped else { return false }
    if sessions[relay] != nil, await pool.hasSession(key(relay)) { return true }
    let key = await pool.openSession(relay: relay, account: account, role: role)
    if let beforeSessionCheck { await beforeSessionCheck() }
    let accepted = await pool.hasSession(key)
    // No await from this check until the session is recorded below.
    if stopped {
      // `stop()` came while the open or the check was in flight and could not see this session: close it again.
      await pool.closeSession(key)
      return false
    }
    guard accepted else {
      updateRelay(relay) { $0.sessionRefused = true }
      return false
    }
    sessions[relay] = role
    updateRelay(relay) {
      $0.role = role
      $0.sessionRefused = false
    }
    return true
  }

  func holdSessionChecks(with hook: @escaping @Sendable () async -> Void) {
    beforeSessionCheck = hook
  }

  func closeSession(_ relay: RelayURL) async {
    guard sessions.removeValue(forKey: relay) != nil else { return }
    await pool.closeSession(key(relay))
    updateRelay(relay) {
      $0.role = nil
      $0.link = nil
    }
  }
}
