import AstrenzaCore
import NostrKit

/// The requests of one relay connection: the REQ queue under `max_subscriptions`, responses in wire order, the EOSE
/// idle timeout, refusals and the limits learned from them, publishes and the messages held for AUTH. It is the one
/// owner of subscription slots: a slot is taken when a REQ (or COUNT) is sent and released only when we send CLOSE,
/// the relay sends CLOSED, a COUNT is answered, or the connection goes away.
public struct RequestMachine: Hashable, Sendable {
  enum Phase: Hashable, Sendable {
    case queued(notBefore: Instant?)
    /// A subscription holds a slot; a publish waits for its OK.
    case active
    case awaitingAuth
  }

  struct Subscription: Hashable, Sendable {
    let id: String
    let request: RequestID
    let mode: RequestMode
    let operation: RequestOperation
    let filters: [Filter]
    var sequence: Int
    var phase: Phase
    var eoseReceived = false
    /// The NIP-67 hints of the EOSE of the current send (read only while `eoseReceived`).
    var eoseHints: [EOSEHint] = []
    /// A stream passed its EOSE idle timeout (reported partial); its real EOSE may still come.
    var idleTimedOut = false
    var answered = false
    var authReplayed = false
    /// It waits for AUTH although the relay did not refuse it (`holdsMessages`).
    var isHeld = false
    /// Sent without AUTH, after that failed: its answer proves nothing.
    var isUnproven = false
    var concurrencyRefusals = 0
    /// When the relay sent EOSE for the current send; a concurrency refusal after the stream stayed open from here for
    /// `RequestConfig.concurrencyRefusalsForgivenAfter` starts the count over.
    var servedAt: Instant?
    /// Events taken since the last send, counted for a search alone (`searchLimit`).
    var taken = 0

    /// A search (NIP-50) and nothing else: what its refusal says is about searching, not about the relay's posts.
    var isSearch: Bool { !filters.isEmpty && filters.allSatisfy { $0.search != nil } }
    /// The most events of one send a search takes until its EOSE; what a stream brings after that is new, and no part of
    /// the answer. Any post may answer one, so only their number bounds what a relay can fill the store with. `nil`: no
    /// search, or one without a limit.
    var searchLimit: Int? {
      let limits = filters.compactMap(\.limit)
      return isSearch && limits.count == filters.count ? limits.reduce(0, +) : nil
    }
  }

  struct Request: Hashable, Sendable {
    let spec: RequestSpec
    var chunks: [String]
    var ends: [String: ChunkEnd] = [:]
  }

  struct Publish: Hashable, Sendable {
    let event: Event
    var sequence: Int
    var phase: Phase
    var authReplayed = false
    /// Times it did not get through (`RequestConfig.publishAttempts`).
    var failures = 0
  }

  public let config: RequestConfig
  public internal(set) var information = RelayInformation()
  public internal(set) var learned = LearnedLimits()
  public internal(set) var connected = false
  /// The relay closed with code 4000; nothing is sent to it again.
  public internal(set) var closedForGood = false
  var subscriptions: [String: Subscription] = [:]
  var requests: [RequestID: Request] = [:]
  var publishes: [EventID: Publish] = [:]
  /// The relay refused a read on this connection with `auth-required`. One that wants AUTH for writes or searches alone
  /// goes on serving reads, whatever becomes of the AUTH.
  public internal(set) var readsNeedAuth = false
  /// The relay may leave direct messages out for a reader it does not know, without a word: reads of them wait for AUTH.
  public internal(set) var holdsMessages = false
  var probeID: String?
  var sequence = 0
  var subscriptionNumber = 0
  var retryAt: Instant?
  /// Per message type (`REQ`, `COUNT`, `EVENT`): nothing of that type is sent before this, after a `rate-limited`.
  var blockedUntil: [String: Instant] = [:]
  var lastDemand = false
  /// The most subscriptions this machine ever had active at once (for tests and diagnostics).
  public internal(set) var peakActive = 0

  public init(config: RequestConfig = RequestConfig()) {
    self.config = config
  }

  public var limits: EffectiveLimits { EffectiveLimits(information: information, learned: learned) }

  /// The request and mode a subscription id belongs to, while the subscription exists.
  public func owner(ofSubscription id: String) -> (request: RequestID, mode: RequestMode)? {
    subscriptions[id].map { ($0.request, $0.mode) }
  }

  /// Subscriptions holding a slot, the probe included.
  public var activeCount: Int {
    subscriptions.values.count { $0.phase == .active } + (probeID == nil ? 0 : 1)
  }

  public var activeSubscriptionIDs: Set<String> {
    Set(subscriptions.values.filter { $0.phase == .active }.map(\.id))
  }

  public mutating func handle(_ input: RequestInput, now: Instant) -> [RequestCommand] {
    var commands: [RequestCommand] = []
    expireLearned(now: now, &commands)
    switch input {
    case .submit, .cancel, .publish, .withdraw, .probe: caller(input, &commands)
    case .connected, .disconnected, .connectAttemptFailed, .closedForGood: connection(input, &commands)
    case .received(let message): received(message, now: now, &commands)
    case .timer(let timer): fired(timer, now: now, &commands)
    case .information(let information): self.information = information
    case .restoreLearned(let learned): restore(learned, now: now)
    case .replayAfterAuth, .failAwaitingAuth, .holdMessages: auth(input, &commands)
    }
    if holdsMessages { holdQueuedMessages(&commands) }
    dispatch(now: now, &commands)
    let demand = hasWork
    if demand != lastDemand {
      lastDemand = demand
      commands.append(.demand(demand))
    }
    return commands
  }

  var hasWork: Bool {
    !subscriptions.isEmpty || !publishes.isEmpty || probeID != nil
  }

  // MARK: - Submitting

  private mutating func caller(_ input: RequestInput, _ commands: inout [RequestCommand]) {
    switch input {
    case .submit(let spec): submit(spec, &commands)
    case .cancel(let id): cancel(id, &commands)
    case .publish(let event) where closedForGood:
      commands.append(.published(event.id, accepted: false, reason: RelayReason("error: \(Self.closedForGoodWords)")))
    // The event is on its way already: its one answer comes.
    case .publish(let event) where publishes[event.id] != nil: break
    case .publish(let event):
      sequence += 1
      publishes[event.id] = Publish(event: event, sequence: sequence, phase: .queued(notBefore: nil))
    case .withdraw(let id): publishes[id] = nil
    default: probe(&commands)
    }
  }

  private mutating func submit(_ spec: RequestSpec, _ commands: inout [RequestCommand]) {
    guard !closedForGood else {
      commands.append(.finished(spec.id, RequestOutcome(ends: [.interrupted])))
      return
    }
    guard spec.operation != .negentropy else {
      // NIP-77 sessions are not plain REQs; they arrive in M2c.
      commands.append(
        .finished(spec.id, RequestOutcome(ends: [.refused("NIP-77 negentropy is not served before M2c")])))
      return
    }
    let chunks: [[Filter]]
    do {
      chunks = try RequestPlanner.plan(
        spec.filters, operation: spec.operation, splitKindClasses: spec.splitKindClasses, limits: limits,
        learned: learned)
    } catch {
      commands.append(.diagnostic(.planningRefused(spec.id, error)))
      commands.append(.finished(spec.id, RequestOutcome(ends: [.refused("planning: \(error)")])))
      return
    }
    var request = Request(spec: spec, chunks: [])
    for filters in chunks {
      subscriptionNumber += 1
      sequence += 1
      let letter = spec.operation == .count ? "c" : (spec.mode == .stream ? "s" : "f")
      let id = "\(config.subscriptionPrefix)\(letter)\(subscriptionNumber)"
      subscriptions[id] = Subscription(
        id: id, request: spec.id, mode: spec.mode, operation: spec.operation, filters: filters, sequence: sequence,
        phase: .queued(notBefore: nil))
      request.chunks.append(id)
    }
    requests[spec.id] = request
  }

  private mutating func cancel(_ id: RequestID, _ commands: inout [RequestCommand]) {
    guard let request = requests[id] else { return }
    for subscriptionID in request.chunks where subscriptions[subscriptionID] != nil {
      closeIfActive(subscriptionID, &commands)
      end(subscriptionID, .cancelled, &commands)
    }
  }

  private mutating func probe(_ commands: inout [RequestCommand]) {
    guard probeID == nil else { return }
    guard connected, activeCount < limits.maxSubscriptions, let nothing = EventID(bytes: Array(repeating: 0, count: 32))
    else {
      commands.append(.probeUnavailable)
      return
    }
    subscriptionNumber += 1
    let id = "\(config.subscriptionPrefix)p\(subscriptionNumber)"
    probeID = id
    commands.append(.send(.req(subscriptionID: id, filters: [Filter(ids: [nothing], kinds: [0], limit: 1)])))
    peakActive = max(peakActive, activeCount)
  }

  // MARK: - Dispatch

  /// Sends the oldest queued publish and as many queued subscriptions as free slots allow, oldest first. Events go out
  /// one at a time, the next after the relay answered: the first one brings the refusal that starts AUTH, and the
  /// others wait for it instead of filling a connection the relay may drop after a few messages.
  mutating func dispatch(now: Instant, _ commands: inout [RequestCommand]) {
    var earliestWait: Instant?
    let blocked = blockedUntil
    func ready(_ notBefore: Instant?, _ type: String) -> Bool {
      let wait = [notBefore, blocked[type]].compactMap { $0 }.max()
      guard let wait, wait > now else { return true }
      earliestWait = min(earliestWait ?? wait, wait)
      return false
    }
    if connected {
      if let publish = publishes.values.min(by: { $0.sequence < $1.sequence }),
        case .queued(let notBefore) = publish.phase, ready(notBefore, "EVENT")
      {
        publishes[publish.event.id]?.phase = .active
        commands.append(.send(.event(publish.event)))
        commands.append(.schedule(.publishAnswer, at: now + config.publishTimeout))
      }
      let queued = subscriptions.values.filter { if case .queued = $0.phase { true } else { false } }
      for subscription in queued.sorted(by: { $0.sequence < $1.sequence }) {
        guard case .queued(let notBefore) = subscription.phase, ready(notBefore, subscription.operation.rawValue)
        else { continue }
        guard activeCount < limits.maxSubscriptions else { break }
        send(subscription, now: now, &commands)
      }
    }
    if earliestWait != retryAt {
      if let earliestWait {
        commands.append(.schedule(.retry, at: earliestWait))
      } else {
        commands.append(.cancel(.retry))
      }
      retryAt = earliestWait
    }
  }

  private mutating func send(_ subscription: Subscription, now: Instant, _ commands: inout [RequestCommand]) {
    subscriptions[subscription.id]?.phase = .active
    subscriptions[subscription.id]?.taken = 0
    peakActive = max(peakActive, activeCount)
    switch subscription.operation {
    case .count: commands.append(.send(.count(subscriptionID: subscription.id, filters: subscription.filters)))
    case .req, .negentropy:
      commands.append(.send(.req(subscriptionID: subscription.id, filters: subscription.filters)))
    }
    commands.append(.schedule(.eoseIdle(subscriptionID: subscription.id), at: now + config.eoseIdleTimeout))
  }

  // MARK: - Ending

  /// Sends CLOSE for an active REQ subscription (which releases its slot).
  mutating func closeIfActive(_ id: String, _ commands: inout [RequestCommand]) {
    guard let subscription = subscriptions[id], subscription.phase == .active else { return }
    if subscription.operation != .count { commands.append(.send(.close(subscriptionID: id))) }
    if !subscription.eoseReceived { commands.append(.cancel(.eoseIdle(subscriptionID: id))) }
  }

  /// Removes a subscription and, when it was the last open chunk of its request, reports the request.
  mutating func end(_ id: String, _ end: ChunkEnd, _ commands: inout [RequestCommand]) {
    guard let subscription = subscriptions.removeValue(forKey: id), var request = requests[subscription.request]
    else { return }
    request.ends[id] = end
    guard request.chunks.allSatisfy({ request.ends[$0] != nil }) else {
      requests[subscription.request] = request
      return
    }
    requests[subscription.request] = nil
    commands.append(
      .finished(subscription.request, RequestOutcome(ends: request.chunks.compactMap { request.ends[$0] })))
  }

  private mutating func fired(_ timer: RequestTimer, now: Instant, _ commands: inout [RequestCommand]) {
    switch timer {
    case .retry: retryAt = nil
    case .publishAnswer:
      if let publish = publishes.values.first(where: { $0.phase == .active }) {
        endPublish(publish.event.id, RelayReason("error: \(Self.unansweredWords)"), &commands)
      }
    case .eoseIdle(let id):
      guard let subscription = subscriptions[id], subscription.phase == .active, !subscription.eoseReceived else {
        return
      }
      if subscription.mode == .stream, subscription.operation == .req {
        subscriptions[id]?.idleTimedOut = true
        commands.append(.caughtUp(subscription.request, .timedOut))
      } else {
        if subscription.operation != .count { commands.append(.send(.close(subscriptionID: id))) }
        end(id, .timedOut, &commands)
      }
    }
  }
}
