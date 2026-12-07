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
    var answered = false
    var authReplayed = false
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
  }

  public let config: RequestConfig
  public internal(set) var information = RelayInformation()
  public internal(set) var learned = LearnedLimits()
  public internal(set) var connected = false
  var subscriptions: [String: Subscription] = [:]
  var requests: [RequestID: Request] = [:]
  var publishes: [EventID: Publish] = [:]
  var probeID: String?
  var sequence = 0
  var subscriptionNumber = 0
  var retryAt: Instant?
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
    switch input {
    case .submit, .cancel, .publish, .probe: caller(input, &commands)
    case .connected: connected = true
    case .disconnected: disconnected(&commands)
    case .received(let message): received(message, now: now, &commands)
    case .timer(let timer): fired(timer, now: now, &commands)
    case .information(let information): self.information = information
    case .restoreLearned(let learned): self.learned = learned
    case .replayAfterAuth: replayAfterAuth()
    case .failAwaitingAuth(let reason): failAwaitingAuth(reason: reason, &commands)
    }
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
    case .publish(let event):
      sequence += 1
      publishes[event.id] = Publish(event: event, sequence: sequence, phase: .queued(notBefore: nil))
    default: probe(&commands)
    }
  }

  private mutating func submit(_ spec: RequestSpec, _ commands: inout [RequestCommand]) {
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

  /// Sends queued publishes and as many queued subscriptions as free slots allow, oldest first.
  mutating func dispatch(now: Instant, _ commands: inout [RequestCommand]) {
    var earliestWait: Instant?
    func ready(_ notBefore: Instant?) -> Bool {
      guard let notBefore, notBefore > now else { return true }
      earliestWait = min(earliestWait ?? notBefore, notBefore)
      return false
    }
    if connected {
      for publish in publishes.values.sorted(by: { $0.sequence < $1.sequence }) {
        guard case .queued(let notBefore) = publish.phase, ready(notBefore) else { continue }
        publishes[publish.event.id]?.phase = .active
        commands.append(.send(.event(publish.event)))
      }
      let queued = subscriptions.values.filter { if case .queued = $0.phase { true } else { false } }
      for subscription in queued.sorted(by: { $0.sequence < $1.sequence }) {
        guard case .queued(let notBefore) = subscription.phase, ready(notBefore) else { continue }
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

  private mutating func disconnected(_ commands: inout [RequestCommand]) {
    connected = false
    probeID = nil
    for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence }) {
      switch subscription.phase {
      case .active, .awaitingAuth:
        if subscription.phase == .active, !subscription.eoseReceived {
          commands.append(.cancel(.eoseIdle(subscriptionID: subscription.id)))
        }
        if subscription.mode == .stream, subscription.operation == .req {
          // A live request is sent again on the next connection.
          subscriptions[subscription.id]?.phase = .queued(notBefore: nil)
          subscriptions[subscription.id]?.eoseReceived = false
          subscriptions[subscription.id]?.authReplayed = false
        } else {
          end(subscription.id, .interrupted, &commands)
        }
      case .queued: break
      }
    }
    for (id, publish) in publishes where publish.phase != .queued(notBefore: nil) {
      publishes[id]?.phase = .queued(notBefore: nil)
      publishes[id]?.authReplayed = false
    }
  }

  private mutating func replayAfterAuth() {
    for (id, subscription) in subscriptions where subscription.phase == .awaitingAuth {
      subscriptions[id]?.phase = .queued(notBefore: nil)
      subscriptions[id]?.authReplayed = true
    }
    for (id, publish) in publishes where publish.phase == .awaitingAuth {
      publishes[id]?.phase = .queued(notBefore: nil)
      publishes[id]?.authReplayed = true
    }
  }

  private mutating func failAwaitingAuth(reason: String, _ commands: inout [RequestCommand]) {
    for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence })
    where subscription.phase == .awaitingAuth {
      end(subscription.id, .refused(reason), &commands)
    }
    for publish in publishes.values.sorted(by: { $0.sequence < $1.sequence }) where publish.phase == .awaitingAuth {
      publishes[publish.event.id] = nil
      commands.append(.published(publish.event.id, accepted: false, reason: RelayReason("auth-required: \(reason)")))
    }
  }

  private mutating func fired(_ timer: RequestTimer, now: Instant, _ commands: inout [RequestCommand]) {
    switch timer {
    case .retry: retryAt = nil
    case .eoseIdle(let id):
      guard let subscription = subscriptions[id], subscription.phase == .active, !subscription.eoseReceived else {
        return
      }
      if subscription.mode == .stream, subscription.operation == .req {
        subscriptions[id]?.eoseReceived = true
        commands.append(.caughtUp(subscription.request, .timedOut))
      } else {
        if subscription.operation != .count { commands.append(.send(.close(subscriptionID: id))) }
        end(id, .timedOut, &commands)
      }
    }
  }
}
