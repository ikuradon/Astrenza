import AstrenzaCore
import Foundation
import NostrKit
import RelayCore

/// The actor shell around the RelayCore sessions (decision 0002, R1, "Transport"; plan 3, 4.1, 5.2). It owns sockets,
/// timers and the sessions per (relay, account), feeds inputs in arrival order and executes the commands the sessions
/// return. It holds no policy: backoff, health, queues, limits and AUTH decisions are the machines'.
///
/// - Every session input carries the monotonic `now` and the wall time (`unixTime`).
/// - Inputs that commands produce (a missing signer, a NIP-11 document) are queued and fed after the current command
///   list, so commands run in the order the session gave them and the actor never suspends between an input and its
///   commands.
/// - A socket's frames go back to the session only while that socket is the session's current one (its generation);
///   frames of a socket we closed or replaced are dropped.
/// - Timer wake-ups count only while their timer is still pending (`HostedTimerDriver`).
/// - Events go through the ingest pipeline: verified once, off this actor, stored, then reported before whatever the
///   session reported after them.
public actor RelayPool {
  struct Slot {
    var session: RelaySession
    /// Sessions opened later for the same key get a new incarnation, so nothing of an earlier one reaches them.
    let incarnation: Int
    let role: RelayRole
    /// Grows on every open and close; frames of an older socket are dropped.
    var generation = 0
    var connection: (any WebSocketConnection)?
    /// The status last reported.
    var status: SessionStatus?
    /// The socket neither opened nor failed yet, and the ledger waits to hear which.
    var isAttempting = false
    var awaited: Set<Awaited> = []
  }

  enum TimerKey: Hashable, Sendable {
    case session(SessionKey, incarnation: Int, SessionTimer)
    /// Most relays have been down for as long as it takes to say so.
    case outage
  }

  struct QueuedInput {
    let key: SessionKey
    let incarnation: Int
    let input: SessionInput
  }

  let configuration: RelayPoolConfiguration
  var sessionLimits: SessionLimits
  let environment: RelayPoolEnvironment
  let ledger: SharedConnectionLedger
  let pipeline: IngestPipeline
  var slots: [SessionKey: Slot] = [:]
  /// `closeSession` calls per key. An open that waited for its learned limits goes on only if no close came while it
  /// waited, so a close cancels every open that started before it and none that started after.
  var closes: [SessionKey: Int] = [:]
  var timers: HostedTimerDriver<TimerKey>
  var outage = PoolOutageMachine()
  var failingAccounts: [RelayURL: Set<PublicKey>] = [:]
  var information: [RelayURL: RelayInformationDocument] = [:]
  var fetchingInformation: Set<RelayURL> = []
  /// Assumed until `follow(lifecycle:)` gives the app's state (or `setForeground` is called).
  var foreground = true
  var path = NetworkPathStatus(available: true)
  /// Signers by account (`setSigner`). The app sets none before an independent check of the AUTH machine found nothing
  /// blocking (decision 0002, "M3 entry blockers for signing").
  var signers: [PublicKey: AttachedSigner] = [:]
  var signerGenerations = 0
  /// Each account's own relays (`setOwnRelays`).
  var ownRelays: [PublicKey: Set<RelayURL>] = [:]
  /// Those of them it takes direct messages on.
  var messageRelays: [PublicKey: Set<RelayURL>] = [:]
  var questions = AuthQuestionBook()
  /// The AUTH answers given in this run: newer than the one a caller of `openSession` read before.
  var authAnswers: [SessionKey: GivenAuthAnswer] = [:]
  var queue: [QueuedInput] = []
  var feeding = false
  var incarnations = 0
  var random: SeededRandom
  var tasks: [Int: Task<Void, Never>] = [:]
  var taskNumber = 0
  /// Wake-ups of moved or cancelled timers, and frames of replaced sockets, that were dropped (for tests).
  var staleTimerWakeUps = 0
  var staleFrames = 0

  public init(configuration: RelayPoolConfiguration, environment: RelayPoolEnvironment) {
    self.configuration = configuration
    self.environment = environment
    ledger = environment.ledger ?? SharedConnectionLedger(clock: environment.monotonicClock)
    sessionLimits = configuration.sessionLimits
    random = SeededRandom(seed: configuration.seed)
    pipeline = IngestPipeline(
      output: environment.output, store: environment.eventStore, persistence: environment.learnedLimits,
      batchLimit: configuration.verificationBatchLimit, cacheCapacity: configuration.verifiedCacheCapacity,
      meter: environment.meter)
    let forwarder = WakeForwarder<TimerKey>()
    timers = HostedTimerDriver(host: environment.timerHost, clock: environment.monotonicClock) {
      await forwarder.wake($0, $1)
    }
    forwarder.connect { [weak self] key, token in await self?.timerWoke(key, token) }
  }

  // MARK: - Sessions

  /// Opens the session of `account` on `relay` (or returns the open one). The session limits are checked when the
  /// session would be created: past them nothing opens, `dropped(.sessionLimitReached)` is reported and the returned
  /// key has no session (`hasSession` is false). Learned limits are restored first, the
  /// relay's NIP-11 document is fetched once per relay, and the session starts in the pool's lifecycle and path state.
  /// `rememberedAuthAnswer` is the user's saved answer for the relay; one given since in this run comes before it.
  /// Without a signer (`setSigner`) AUTH cannot complete and relays that want it for reads are reported as routes that
  /// cannot serve the account. A `closeSession` while the limits load cancels the opens that started before it (they
  /// return with no session and no socket); an open that starts after the close opens the session. Concurrent opens
  /// of one key end with one session: the first to finish loading opens it, the others return it.
  @discardableResult
  public func openSession(
    relay: RelayURL, account: PublicKey, role: RelayRole, rememberedAuthAnswer: AuthAnswer? = nil
  ) async -> SessionKey {
    let key = SessionKey(relay: relay, account: account)
    guard slots[key] == nil else { return key }
    let closesBefore = closes[key, default: 0]
    let persisted = await environment.learnedLimits?.load(relay: relay)
    // Closed while the limits loaded: cancelled. Opened by a concurrent call meanwhile: that session is the one.
    guard closes[key, default: 0] == closesBefore, slots[key] == nil else { return key }
    guard admits(role) else {
      emit(.dropped(.sessionLimitReached(key)))
      return key
    }
    incarnations += 1
    let context = AuthContext(
      isOwnRelay: ownRelays[account]?.contains(relay) ?? role.isOwnRelay,
      isMessageRelay: messageRelays[account]?.contains(relay) ?? false,
      rememberedAnswer: authAnswers[key]?.answer ?? rememberedAuthAnswer, hasSigner: signers[account] != nil,
      mayAsk: role != .discovery)
    let session = RelaySession(
      relay: relay, account: account, policy: role.policy, auth: context, random: random.fork(UInt64(incarnations)),
      connectionConfig: configuration.connections[relay] ?? configuration.connection,
      requestConfig: configuration.request, authConfig: configuration.auth)
    slots[key] = Slot(session: session, incarnation: incarnations, role: role)
    if !slots.keys.contains(where: { $0.relay == relay && $0 != key }) {
      runOutage(outage.handle(.relayAdded(relay), now: now))
    }
    if let persisted {
      feed(
        .restoreLearned(persisted.restored(mapping: clockMapping(environment.monotonicClock, environment.wallClock))),
        to: key)
    }
    if let document = information[relay] {
      feed(.information(RelayInformation(document: document)), to: key)
    } else {
      fetchInformation(relay)
    }
    if !path.available { feed(.networkPath(available: false), to: key) }
    feed(foreground ? .foreground : .background, to: key)
    return key
  }

  /// Closes a session: its socket closes, its timers stop, its questions are withdrawn, and anything still on the way
  /// to it (frames, timers, signer results) is dropped. A late answer to its question is still remembered.
  public func closeSession(_ key: SessionKey) {
    closes[key, default: 0] += 1
    attemptEnded(key, reached: false)
    guard let slot = slots.removeValue(forKey: key) else { return }
    slot.connection?.close(code: ConnectionMachine.normalCloseCode)
    for timer in timers.pendingKeys {
      if case .session(key, _, _) = timer { timers.cancel(timer) }
    }
    for id in questions.withdrawAll(session: key) { emit(.authQuestionWithdrawn(id)) }
    if failingAccounts[key.relay]?.remove(key.account) != nil, failingAccounts[key.relay]?.isEmpty == true {
      runOutage(outage.handle(.relayFailing(key.relay, false), now: now))
    }
    if !slots.keys.contains(where: { $0.relay == key.relay }) {
      runOutage(outage.handle(.relayRemoved(key.relay), now: now))
    } else {
      noteOpen(key.relay)
    }
    emit(.sessionClosed(key))
  }

  public var sessionKeys: [SessionKey] { slots.keys.sorted() }

  public func hasSession(_ key: SessionKey) -> Bool { slots[key] != nil }

  /// The limits the session plans a request submitted now with (its relay's NIP-11 limits narrowed by learned ones);
  /// `nil` without a session.
  public func limits(_ key: SessionKey) -> EffectiveLimits? { slots[key]?.session.requests.limits }

  /// Changes the session limits (for example when mobile data mode changes the relay budget). Sessions already open
  /// stay; the limits apply to the next opens.
  public func setSessionLimits(_ limits: SessionLimits) {
    sessionLimits = limits
  }

  /// Whether one more session of the role fits the session limits.
  func admits(_ role: RelayRole) -> Bool {
    if let cap = sessionLimits.socketCap, slots.count >= cap { return false }
    guard role != .discovery, let budget = sessionLimits.relayBudget else { return true }
    return slots.values.count { $0.role != .discovery } < budget
  }

  /// Submits a request; false when the session is not open, or when the pool may not send it there
  /// (`RelayPoolEnvironment.mayRead`).
  @discardableResult
  public func submit(_ spec: RequestSpec, to key: SessionKey) -> Bool {
    guard slots[key] != nil, environment.mayRead?(key.relay, spec.filters) ?? true else { return false }
    countUse(of: key, asking: spec.filters)
    if RelayPurposes(asked: spec.filters, ofOwn: false) == .messages { awaits(.messages(spec.id), on: key) }
    feed(.submit(spec), to: key)
    return true
  }

  /// Sends a signed event to the session's relay; false when the session is not open. Events of a session go out one at
  /// a time, in order. The one answer comes as `PoolEvent.published`, also when the event does not get through; it may
  /// wait as long as the user takes to answer an AUTH question. A session that closes first gives none.
  @discardableResult
  public func publish(_ event: Event, to key: SessionKey) -> Bool {
    guard slots[key] != nil else { return false }
    countUse(of: key, sending: event)
    if RelayPurposes(sent: event, toOwn: false) == .messages { awaits(.message(event.id), on: key) }
    feed(.publish(event), to: key)
    return true
  }

  /// The event is not sent to the session's relay any more, nor again after a reconnect. No `PoolEvent.published`
  /// comes for it.
  public func withdraw(_ event: EventID, on key: SessionKey) {
    isOver(.message(event), on: key)
    feed(.withdraw(event), to: key)
  }

  public func cancel(_ request: RequestID, on key: SessionKey) {
    isOver(.messages(request), on: key)
    feed(.cancel(request), to: key)
  }

  // MARK: - Lifecycle and network path

  /// The app entered the foreground (true) or the background (false). Every connection closes in the background and
  /// reconnects in the foreground (the machines decide; decision 0002).
  public func setForeground(_ value: Bool) {
    guard value != foreground else { return }
    foreground = value
    runOutage(outage.handle(.foreground(value), now: now))
    for key in slots.keys.sorted() { feed(value ? .foreground : .background, to: key) }
    if value {
      // A NIP-11 fetch that failed is tried again on the next foreground.
      for relay in Set(slots.keys.map(\.relay)).sorted() where information[relay] == nil { fetchInformation(relay) }
    }
  }

  /// A network path update. Sessions hear about a change of availability or interfaces (an immediate retry, or a
  /// probe of open sockets); the pool's outage rule resets the backoff of failing relays when the path returns.
  public func setNetworkPath(_ status: NetworkPathStatus) {
    guard status.available != path.available || status.interfaces != path.interfaces else {
      path = status
      return
    }
    path = status
    runOutage(outage.handle(.networkPath(available: status.available), now: now))
    for key in slots.keys.sorted() { feed(.networkPath(available: status.available), to: key) }
  }

  // MARK: - Quiescence

  /// Returns when the work started so far has settled: NIP-11 fetches and signers have answered and been fed, and the
  /// pipeline has reported everything (tests: quiescence is explicit, decision 0002).
  public func drain() async {
    while let task = tasks.values.first {
      await task.value
    }
    await pipeline.waitUntilIdle()
  }

  var now: Instant { environment.monotonicClock.now }

  // MARK: - Feeding

  /// Feeds an input to a session now, then any inputs its commands queued, in order.
  func feed(_ input: SessionInput, to key: SessionKey) {
    guard let incarnation = slots[key]?.incarnation else { return }
    feed(input, to: key, incarnation: incarnation)
  }

  func feed(_ input: SessionInput, to key: SessionKey, incarnation: Int) {
    queue.append(QueuedInput(key: key, incarnation: incarnation, input: input))
    guard !feeding else { return }
    feeding = true
    defer { feeding = false }
    while !queue.isEmpty {
      let next = queue.removeFirst()
      guard slots[next.key]?.incarnation == next.incarnation else { continue }
      let unixTime = environment.wallClock.unixSeconds
      guard let commands = slots[next.key]?.session.handle(next.input, now: now, unixTime: unixTime) else { continue }
      for command in commands { execute(command, key: next.key, incarnation: next.incarnation) }
      reportStatus(next.key, incarnation: next.incarnation)
    }
  }

  /// Reports the session's status when it changed since the last report.
  private func reportStatus(_ key: SessionKey, incarnation: Int) {
    guard let slot = slots[key], slot.incarnation == incarnation else { return }
    let status = SessionStatus(slot.session)
    guard status != slot.status else { return }
    slots[key]?.status = status
    countFailures(from: slot.status?.failures ?? 0, to: status.failures, on: key.relay)
    if status.phase != slot.status?.phase { noteOpen(key.relay) }
    emit(.status(key, status))
  }

  func emit(_ event: PoolEvent) {
    pipeline.enqueue(.output(event))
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

  func timerWoke(_ key: TimerKey, _ token: TimerToken) {
    guard timers.fire(key, token: token) else {
      staleTimerWakeUps += 1
      return
    }
    switch key {
    case .session(let session, let incarnation, let timer): feed(.timer(timer), to: session, incarnation: incarnation)
    case .outage: runOutage(outage.handle(.holdEnded, now: now))
    }
  }
}
