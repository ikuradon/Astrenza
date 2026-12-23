import AstrenzaCore
import NostrCrypto
import NostrKit
import RelayCore
import RelayPool
import RemoteSigner
import WalletCore

/// The actor shell around `WalletMachine`: it owns the relays, the timers and who waits, feeds the inputs in arrival
/// order and runs the commands, like the remote signer's (`SignerLink`).
///
/// The relays are its own `RelayPool`, apart from the account's: other relays, under the key of this connection, and
/// nothing of it reaches the store. They open with the first request and close when nothing was asked for a while.
actor WalletLink {
  /// Something the pool does, in the order it was wanted. The link itself never waits for the pool.
  private struct Step: Sendable {
    let run: @Sendable (RelayPool) async -> Void
  }

  private enum Timer: Hashable, Sendable {
    case machine
    case idle
  }

  private struct Waiting {
    let continuation: CheckedContinuation<Result<WalletAnswer, WalletFailure>, Never>
    var sent: (event: EventID, relay: RelayURL)?
  }

  private let environment: SignerEnvironment
  private let connection: WalletConnection
  private let client: PublicKey
  private var machine: WalletMachine
  private let steps: AsyncStream<Step>.Continuation
  private var timers: HostedTimerDriver<Timer>
  private var waiting: [WalletRequestID: Waiting] = [:]
  private var requests = 0
  private var followers: [Task<Void, Never>] = []
  private var isOpen = false
  private var isClosed = false
  private var isForeground = true
  private var isAsleep = false
  private var endBackgroundTime: (@Sendable () -> Void)?

  private static let subscription = RequestID("wallet")
  /// How long the relays stay open after the last answer: the next zap often follows soon.
  private static let idle = Interval.seconds(60)

  init(connection: WalletConnection, environment: SignerEnvironment, limits: WalletLimits) {
    self.connection = connection
    self.environment = environment
    machine = WalletMachine(connection, limits: limits)
    let signer = connection.relaySigner
    client = signer.publicKey
    var configuration = RelayPoolConfiguration(seed: .random(in: .min ... .max))
    // The pool sends an event again when the connection was lost before the relay answered. Never here: the wallet may
    // have it, and the machine alone decides what is asked twice.
    configuration.request.publishAttempts = 1
    // Some relays never say that they passed an event on, and the next request waits that long there.
    configuration.request.publishTimeout = .seconds(10)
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
    steps.yield(Step { await $0.setSigner(signer, for: signer.publicKey) })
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
    for follower in followers { follower.cancel() }
    endBackgroundTime?()
  }

  // MARK: - Asking

  /// The wallet's answer. It ends at the latest with the machine's time limit, and at once when the link is closed. A
  /// caller that is cancelled still gets it: what was sent is sent, and how it ended has to be known.
  func ask(_ call: WalletCall) async -> Result<WalletAnswer, WalletFailure> {
    guard !isClosed else { return .failure(WalletFailure(.ended, mayHaveArrived: false)) }
    open()
    requests += 1
    let id = WalletRequestID(requests)
    return await withCheckedContinuation { continuation in
      waiting[id] = Waiting(continuation: continuation)
      feed(.ask(id, call))
    }
  }

  /// Ends every request and closes the relays. Nothing opens again.
  func close() {
    guard !isClosed else { return }
    isClosed = true
    feed(.close)
    for follower in followers { follower.cancel() }
    steps.finish()
  }

  // MARK: - Relays

  private func open() {
    follow()
    timers.cancel(.idle)
    guard !isOpen else { return }
    isOpen = true
    let (client, relays) = (client, connection.relays)
    let spec = RequestSpec(id: Self.subscription, mode: .stream, filters: machine.filters)
    steps.yield(
      Step { pool in
        for relay in relays {
          // One of the account's own to this pool: it stays open, and AUTH takes the key of this connection.
          await pool.submit(spec, to: await pool.openSession(relay: relay, account: client, role: .own))
        }
      })
  }

  private func closeRelays() {
    guard isOpen, !machine.isWaiting else { return }
    isOpen = false
    let (client, relays) = (client, connection.relays)
    steps.yield(
      Step { pool in for relay in relays { await pool.closeSession(SessionKey(relay: relay, account: client)) } })
    for relay in relays { feed(.unserved(relay)) }
  }

  private func receive(_ events: [PoolEvent]) {
    for event in events {
      switch event {
      case .events(let key, _, let events): for event in events { feed(.received(event.event, from: key.relay)) }
      // A relay that leaves out the end of what it has stored passes on what is new all the same.
      case .streamServed(let key, _, _), .caughtUp(let key, _, .timedOut): feed(.served(key.relay))
      case .streamInterrupted(let key, _, _), .sessionClosed(let key), .finished(let key, _, _):
        feed(.unserved(key.relay))
      case .published(_, let id, accepted: false, let reason): if Self.isRefusal(reason) { feed(.notTaken(id)) }
      default: break
      }
    }
  }

  /// Whether the relay said that it did not pass the event on. Any other word, and none, leaves that open.
  private static func isRefusal(_ reason: RelayReason) -> Bool {
    guard let prefix = reason.prefix else { return false }
    return [.authRequired, .blocked, .invalid, .mute, .pow, .restricted].contains(prefix)
  }

  // MARK: - The machine

  private func feed(_ input: WalletMachine.Input) {
    for command in machine.handle(input, now: environment.monotonicClock.now) { run(command) }
    keepRunning()
  }

  private func run(_ command: WalletMachine.Command) {
    switch command {
    case .send(let outgoing): send(outgoing)
    case .ended(let id, let result):
      let ended = waiting.removeValue(forKey: id)
      if let sent = ended?.sent { withdraw(sent.event, from: sent.relay) }
      ended?.continuation.resume(returning: result)
      if !machine.isWaiting, !isClosed { timers.schedule(.idle, at: environment.monotonicClock.now + Self.idle) }
    case .schedule(let deadline?): timers.schedule(.machine, at: deadline)
    case .schedule(nil): timers.cancel(.machine)
    }
  }

  private func woke(_ timer: Timer, _ token: TimerToken) {
    guard timers.fire(timer, token: token) else { return }
    switch timer {
    case .machine: feed(.timer)
    case .idle: closeRelays()
    }
  }

  private func send(_ outgoing: WalletMachine.Outgoing) {
    // It fails for a wallet's key that is none.
    guard let event = try? connection.event(of: outgoing, now: environment.wallClock.unixSeconds) else {
      return feed(.unsendable(outgoing.id))
    }
    // Before it goes out: the answer names it.
    feed(.made(outgoing.id, event.id))
    if let older = waiting[outgoing.id]?.sent { withdraw(older.event, from: older.relay) }
    waiting[outgoing.id]?.sent = (event.id, outgoing.relay)
    let key = SessionKey(relay: outgoing.relay, account: client)
    steps.yield(Step { await $0.publish(event, to: key) })
  }

  /// A relay that did not get it yet need not any more.
  private func withdraw(_ event: EventID, from relay: RelayURL) {
    let key = SessionKey(relay: relay, account: client)
    steps.yield(Step { await $0.withdraw(event, on: key) })
  }
}

// Foreground and background.
extension WalletLink {
  private func follow() {
    guard followers.isEmpty else { return }
    let subscription = environment.lifecycle.subscribe()
    followers.append(
      Task { [weak self] in
        let snapshot = await subscription.snapshot()
        await self?.setForeground(snapshot.isForeground)
        for await change in subscription.changes where change.number > snapshot.after {
          await self?.setForeground(change.isForeground)
        }
      })
    if let paths = environment.paths {
      let statuses = paths.statuses()
      followers.append(
        Task { [weak self] in
          for await status in statuses { await self?.setPath(status) }
        })
    }
  }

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
    let isBusy = !isClosed && machine.isWaiting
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
