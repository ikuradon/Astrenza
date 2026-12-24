import AstrenzaCore
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import SignerCore

/// Whether the signer is there, as far as the last request shows.
public enum SignerCondition: Hashable, Sendable {
  /// Nothing came back yet.
  case asking
  case answers
  case fails(SignerFailure)
}

/// What the app shows of a connection to a remote signer.
public enum SignerEvent: Hashable, Sendable {
  case condition(SignerCondition)
  /// The page to ask the user about, or none any more.
  case page(SignerPage?)
  /// The signer moved to other relays: the kept connection has to name them.
  case relays([RelayURL])
}

/// The actor shell around `SignerMachine`: it owns the relays, the timer and who waits, feeds the inputs in arrival
/// order and runs the commands.
///
/// The relays are its own `RelayPool`, apart from the account's: other relays, under the key made for this connection,
/// and nothing of it reaches the store. Nothing opens before the first request.
actor SignerLink {
  private struct Sent {
    let attempt: Int
    let event: Event
  }

  /// Something the pool does, in the order it was wanted. The link itself never waits for the pool.
  private struct Step: Sendable {
    let run: @Sendable (RelayPool) async -> Void
  }

  private enum Timer: Hashable, Sendable {
    case machine
  }

  nonisolated let events: AsyncStream<SignerEvent>
  private let report: AsyncStream<SignerEvent>.Continuation
  private let environment: SignerEnvironment
  private let clientKey: SecretKey
  private var machine: SignerMachine
  private var relays: [RelayURL]
  private let steps: AsyncStream<Step>.Continuation
  private var timers: HostedTimerDriver<Timer>
  private var waiting: [SignerRequestID: CheckedContinuation<Result<SignerAnswer, SignerFailure>, Never>] = [:]
  private var waitingForSigner: CheckedContinuation<PublicKey?, Never>?
  private var sent: [SignerRequestID: Sent] = [:]
  private var condition = SignerCondition.asking
  private var followers: [Task<Void, Never>] = []
  private var isOpen = false
  private var followsPaths = false
  private var isClosed = false
  /// Relays that ended the subscription for good; the next request asks them once more.
  private var unsubscribed: Set<RelayURL> = []
  private var isForeground = true
  private var isAsleep = false
  /// A connection is being made: more follows after each answer.
  private var isPairing: Bool
  private var endBackgroundTime: (@Sendable () -> Void)?

  private static let subscription = RequestID("signer")

  init(
    machine: SignerMachine, clientKey: SecretKey, relays: [RelayURL], isPairing: Bool, environment: SignerEnvironment
  ) {
    self.machine = machine
    self.clientKey = clientKey
    self.relays = relays
    self.isPairing = isPairing
    self.environment = environment
    (events, report) = AsyncStream.makeStream()
    var configuration = RelayPoolConfiguration(seed: .random(in: .min ... .max))
    // Some relays never say that they passed an ephemeral event on, and the next request waits that long there.
    configuration.request.publishTimeout = .seconds(10)
    for relay in relays where relay.isOnThisDevice {
      configuration.connections[relay, default: configuration.connection].backoffCap =
        environment.limits.retryOnThisDevice
    }
    let output = PoolOutputForwarder()
    let pool = RelayPool(
      configuration: configuration,
      environment: RelayPoolEnvironment(
        transport: environment.transport, informationFetcher: environment.informationFetcher,
        timerHost: environment.timerHost, monotonicClock: environment.monotonicClock,
        wallClock: environment.wallClock, output: output))
    let (stream, steps) = AsyncStream<Step>.makeStream()
    self.steps = steps
    let forwarder = WakeForwarder<Timer>()
    timers = HostedTimerDriver(host: environment.timerHost, clock: environment.monotonicClock) {
      await forwarder.wake($0, $1)
    }
    Task {
      for await step in stream { await step.run(pool) }
      // Closed, or nobody holds the link any more.
      for key in await pool.sessionKeys { await pool.closeSession(key) }
    }
    output.connect { [weak self] in await self?.receive($0) }
    forwarder.connect { [weak self] in await self?.woke($0, $1) }
  }

  deinit {
    steps.finish()
    report.finish()
    for follower in followers { follower.cancel() }
    endBackgroundTime?()
  }

  // MARK: - Asking

  /// The signer's answer. It ends at the latest with the machine's time limit, and at once when the caller's task is
  /// cancelled or the link is closed.
  func ask(_ call: SignerCall) async throws(SignerFailure) -> SignerAnswer {
    guard !isClosed else { throw .ended }
    open()
    subscribeAgain()
    let id = SignerRequestID.random()
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        waiting[id] = continuation
        feed(.ask(id, call))
      }
    } onCancel: {
      Task { await self.feed(.cancel(id)) }
    }
    // Many signers do not know `switch_relays`, and some say nothing to it: that is no word on whether they are there.
    if case .relays = call, case .failure = result { return try result.get() }
    note(result)
    return try result.get()
  }

  /// The signer that answered the invitation; nil when the link was closed or the caller's task was cancelled first.
  func foundSigner() async -> PublicKey? {
    guard !isClosed, waitingForSigner == nil else { return nil }
    if let signer = machine.signer { return signer }
    open()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { waitingForSigner = $0 }
    } onCancel: {
      Task { await self.close() }
    }
  }

  func answer(_ page: SignerPage, open: Bool) {
    feed(.answerPage(page, open: open))
  }

  /// Ends every request and closes the relays. Nothing opens again.
  func close() {
    guard !isClosed else { return }
    isClosed = true
    isPairing = false
    feed(.close)
    waitingForSigner?.resume(returning: nil)
    waitingForSigner = nil
    for follower in followers { follower.cancel() }
    steps.finish()
    report.finish()
  }

  private func note(_ result: Result<SignerAnswer, SignerFailure>) {
    switch result {
    // A no is an answer too. One that signs for another account stays that until it signs for this one again.
    case .success, .failure(.refused), .failure(.wrongAnswer), .failure(.unusablePage):
      if condition != .fails(.otherAccount) { note(.answers) }
    // It was there to name its page. After one that signs, this says nothing new.
    case .failure(.declined):
      if condition != .answers, condition != .fails(.otherAccount) { note(.fails(.declined)) }
    // They say nothing of the signer.
    case .failure(.ended), .failure(.tooLong): break
    case .failure(let failure): note(.fails(failure))
    }
  }

  func note(_ new: SignerCondition) {
    guard new != condition else { return }
    condition = new
    report.yield(.condition(new))
  }

  // MARK: - Relays

  private func open() {
    guard !isOpen else { return }
    isOpen = true
    let signer = ClientSigner(key: clientKey)
    steps.yield(Step { await $0.setSigner(signer, for: signer.publicKey) })
    connect(relays)
    let subscription = environment.lifecycle.subscribe()
    followers.append(
      Task { [weak self] in
        let snapshot = await subscription.snapshot()
        await self?.setForeground(snapshot.isForeground)
        for await change in subscription.changes where change.number > snapshot.after {
          await self?.setForeground(change.isForeground)
        }
      })
    followPaths()
  }

  /// A signer on this device is there without a network, and stays while the network changes.
  private func followPaths() {
    guard !followsPaths, !relays.contains(where: \.isOnThisDevice), let paths = environment.paths else { return }
    followsPaths = true
    let statuses = paths.statuses()
    followers.append(
      Task { [weak self] in
        for await status in statuses { await self?.setPath(status) }
      })
  }

  private func connect(_ relays: [RelayURL]) {
    let client = clientKey.publicKey
    let spec = RequestSpec(id: Self.subscription, mode: .stream, filters: [machine.filter])
    steps.yield(
      Step { pool in
        for relay in relays {
          // One of the account's own to this pool: it stays open, and AUTH takes the key made for this connection,
          // which says nothing about the account.
          await pool.submit(spec, to: await pool.openSession(relay: relay, account: client, role: .own))
        }
      })
  }

  private func subscribeAgain() {
    let ended = unsubscribed.intersection(relays)
    unsubscribed = []
    if !ended.isEmpty { connect(ended.sorted()) }
  }

  /// The signer decides where it is asked (`switch_relays`).
  func use(_ named: [RelayURL]) {
    let new = SignerRelays.named(named, after: relays)
    guard !isClosed, !named.isEmpty, Set(new) != Set(relays) else { return }
    let (left, added) = (relays.filter { !new.contains($0) }, new.filter { !relays.contains($0) })
    relays = new
    followPaths()
    feed(.relays(new))
    connect(added)
    let client = clientKey.publicKey
    steps.yield(
      Step { pool in for relay in left { await pool.closeSession(SessionKey(relay: relay, account: client)) } })
    report.yield(.relays(new))
  }

  private func receive(_ events: [PoolEvent]) {
    for event in events {
      switch event {
      case .events(_, _, let events): for event in events { feed(.received(event.event)) }
      // A relay that leaves out the end of what it has stored passes on what is new all the same.
      case .streamServed(let key, _, _), .caughtUp(let key, _, .timedOut): feed(.served(key.relay))
      case .streamInterrupted(let key, _, _), .sessionClosed(let key): feed(.unserved(key.relay))
      case .finished(let key, _, _):
        unsubscribed.insert(key.relay)
        feed(.unserved(key.relay))
      case .published(let key, let id, accepted: false, let reason): refused(id, by: key.relay, reason)
      default: break
      }
    }
  }

  private func refused(_ event: EventID, by relay: RelayURL, _ reason: RelayReason) {
    // No answer to it, or not now: the signer may have it all the same.
    if let prefix = reason.prefix, [.error, .rateLimited, .duplicate].contains(prefix) { return }
    guard let id = sent.first(where: { $0.value.event.id == event })?.key else { return }
    feed(.notTaken(id, by: relay))
  }

  // MARK: - The machine

  private func feed(_ input: SignerMachine.Input) {
    for command in machine.handle(input, now: environment.monotonicClock.now) { run(command) }
    keepRunning()
  }

  private func run(_ command: SignerMachine.Command) {
    switch command {
    case .send(let outgoing, let relays): send(outgoing, on: relays)
    case .ended(let id, let result):
      if let event = sent.removeValue(forKey: id)?.event.id { withdraw(event) }
      waiting.removeValue(forKey: id)?.resume(returning: result)
    case .found(let signer):
      waitingForSigner?.resume(returning: signer)
      waitingForSigner = nil
    case .page(let page): report.yield(.page(page))
    case .schedule(let deadline?): timers.schedule(.machine, at: deadline)
    case .schedule(nil): timers.cancel(.machine)
    }
  }

  private func woke(_ timer: Timer, _ token: TimerToken) {
    if timers.fire(timer, token: token) { feed(.timer) }
  }

  private func send(_ outgoing: SignerMachine.Outgoing, on relays: [RelayURL]) {
    if sent[outgoing.id]?.attempt != outgoing.attempt {
      guard let event = event(of: outgoing) else { return feed(.unsendable(outgoing.id)) }
      // A relay that is away would still get the older one when it is back, a `connect` whose secret was used too.
      if let older = sent[outgoing.id]?.event.id { withdraw(older) }
      sent[outgoing.id] = Sent(attempt: outgoing.attempt, event: event)
    }
    guard let event = sent[outgoing.id]?.event else { return }
    let client = clientKey.publicKey
    steps.yield(
      Step { pool in
        for relay in relays { await pool.publish(event, to: SessionKey(relay: relay, account: client)) }
      })
  }

  /// Encrypted to the signer and signed with the key of this connection.
  private func event(of outgoing: SignerMachine.Outgoing) -> Event? {
    guard let content = try? clientKey.encryptNIP44(outgoing.text, to: outgoing.signer) else { return nil }
    return try? clientKey.sign(
      EventDraft(
        kind: SignerMachine.kind, content: content, tags: [["p", outgoing.signer.hex]],
        createdAt: environment.wallClock.unixSeconds))
  }

  /// A relay that did not take it yet need not any more.
  private func withdraw(_ event: EventID) {
    let (relays, client) = (relays, clientKey.publicKey)
    steps.yield(
      Step { pool in
        for relay in relays { await pool.withdraw(event, on: SessionKey(relay: relay, account: client)) }
      })
  }

}

// Foreground and background.
extension SignerLink {

  private func setPath(_ status: NetworkPathStatus) {
    steps.yield(Step { await $0.setNetworkPath(status) })
  }

  private func setForeground(_ value: Bool) {
    isForeground = value
    guard value else {
      if endBackgroundTime == nil { sleep() }
      return
    }
    guard isAsleep else { return }
    isAsleep = false
    steps.yield(Step { await $0.setForeground(true) })
    feed(.resumed)
  }

  private func sleep() {
    guard !isForeground, !isAsleep, !isClosed else { return }
    isAsleep = true
    feed(.paused)
    steps.yield(Step { await $0.setForeground(false) })
  }

  /// Asks for background time as long as something is waited for: from the start, since it is too late once the app is
  /// in the background.
  private func keepRunning() {
    let isBusy = !isClosed && (isPairing || machine.isWaiting)
    if isBusy, !isAsleep, endBackgroundTime == nil {
      endBackgroundTime = environment.backgroundTime.begin { [weak self] in Task { await self?.timeIsUp() } }
    } else if !isBusy, let end = endBackgroundTime {
      endBackgroundTime = nil
      sleep()
      end()
    }
  }

  private func timeIsUp() {
    guard let end = endBackgroundTime else { return }
    endBackgroundTime = nil
    sleep()
    // Only once the relays are closed.
    steps.yield(Step { _ in end() })
  }
}

/// The key of a connection, for relays that want to know who listens (NIP-42).
private struct ClientSigner: EventSigner {
  let key: SecretKey

  var publicKey: PublicKey { key.publicKey }

  func sign(_ draft: EventDraft) async throws -> Event { try key.sign(draft) }
}
