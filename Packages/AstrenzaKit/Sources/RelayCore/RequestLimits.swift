import AstrenzaCore
import NostrKit

// Limits learned from refusals (decision 0002, "Transport"): the concurrency ladder, the rate ladder, the per-filter
// memory and relay classes. Every change is emitted as `persistLearned`.
extension RequestMachine {
  mutating func expireLearned(now: Instant, _ commands: inout [RequestCommand]) {
    guard let fresh = learned.expired(at: now) else { return }
    learned = fresh
    commands.append(.persistLearned(learned))
  }

  mutating func restore(_ learned: LearnedLimits, now: Instant) {
    self.learned = learned
    self.learned.stampUndated(at: now)
  }

  mutating func lowerConcurrencyCap(to cap: Int, now: Instant, _ commands: inout [RequestCommand]) {
    let cap = max(1, cap)
    guard cap < limits.maxSubscriptions else { return }
    learned.concurrencyCap = cap
    learned.learnedAt[.concurrencyCap] = now
    commands.append(.diagnostic(.concurrencyCapLearned(cap)))
    commands.append(.persistLearned(learned))
  }

  /// A subscription refused for concurrency (CLOSED or NOTICE; its slot is already free): lower the cap, and send it
  /// again after a growing delay, or end it after `concurrencyRefusalLimit` refusals.
  mutating func concurrencyRefused(
    _ id: String, activeBefore: Int, endAs ending: ChunkEnd, now: Instant, _ commands: inout [RequestCommand]
  ) {
    lowerConcurrencyCap(to: activeBefore - 1, now: now, &commands)
    let refusals = (subscriptions[id]?.concurrencyRefusals ?? 0) + 1
    guard refusals < config.concurrencyRefusalLimit else {
      commands.append(.diagnostic(.closed(subscriptionID: id, RelayReason("concurrency refused \(refusals) times"))))
      end(id, ending, &commands)
      return
    }
    subscriptions[id]?.concurrencyRefusals = refusals
    let delay = min(config.rateCap, config.rateBase * (Int64(1) << Int64(min(refusals - 1, 20))))
    subscriptions[id]?.phase = .queued(notBefore: now + delay)
  }

  /// The delay before the next message of this type: the relay's delay when it gave one, up to `relayDelayCap` and never
  /// less than the ladder step; the ladder grows with each refusal. No delay from the relay is not permission to retry
  /// at once. Every message of the type waits it out, queued or submitted later (NIP-01 `rate-limited`).
  mutating func rateDelay(
    _ operation: String, reason: RelayReason, now: Instant, _ commands: inout [RequestCommand]
  ) -> Interval {
    let level = learned.rateLevel[operation, default: 0]
    let ladder = min(config.rateCap, config.rateBase * (Int64(1) << Int64(min(level, 20))))
    let relayDelay = Interval.milliseconds(Int64(reason.retryAfterMilliseconds ?? 0))
    let delay = max(ladder, min(relayDelay, config.relayDelayCap))
    learned.rateLevel[operation] = level + 1
    blockedUntil[operation] = max(blockedUntil[operation] ?? now, now + delay)
    commands.append(.diagnostic(.rateLimited(operation: operation, retryAfter: delay)))
    commands.append(.persistLearned(learned))
    return delay
  }

  mutating func resetRateLevel(_ operation: String, _ commands: inout [RequestCommand]) {
    guard learned.rateLevel[operation] != nil else { return }
    learned.rateLevel[operation] = nil
    commands.append(.persistLearned(learned))
  }

  /// A refusal that is not AUTH, rate or concurrency: remember the filter shapes (a shape closed often is not sent
  /// again; `error:` is the relay's own trouble and `blocked:` refuses us, not the filter, so neither counts) and a
  /// relay class if the text names one (the requests it refuses then leave this relay). A refused search teaches
  /// nothing: the posts its other fields name are served.
  mutating func learnRefusal(
    of subscription: Subscription, reason: RelayReason, now: Instant, _ commands: inout [RequestCommand]
  ) {
    guard !subscription.isSearch else { return }
    let countsAgainstShape = reason.prefix != .error && reason.prefix != .blocked
    for shape in Set(subscription.filters.filter { $0.search == nil }.map(\.shape)).sorted() where countsAgainstShape {
      let count = learned.refusedShapes[shape, default: 0] + 1
      learned.refusedShapes[shape] = count
      learned.learnedAt[.shape(shape)] = now
      if count == LearnedLimits.refusedShapeThreshold {
        commands.append(.diagnostic(.filterShapeRefused(shape, count: count)))
      }
    }
    if let relayClass = RefusalText.relayClass(reason.raw), !learned.classes.contains(relayClass) {
      learned.classes.insert(relayClass)
      learned.learnedAt[.relayClass(relayClass)] = now
      commands.append(.diagnostic(.relayClassLearned(relayClass)))
      // What still waits and the relay does not serve leaves it.
      let queued = subscriptions.values.filter { if case .queued = $0.phase { true } else { false } }
        .filter { $0.id != subscription.id && relayClass.refuses($0.filters) }
      for waiting in queued.sorted(by: { $0.sequence < $1.sequence }) {
        end(waiting.id, .refused("relay is \(relayClass.rawValue)"), &commands)
      }
    }
    commands.append(.persistLearned(learned))
  }

  /// The relay answered a subscription in full: its shapes are served after all.
  mutating func shapesServed(_ subscription: Subscription, _ commands: inout [RequestCommand]) {
    let served = Set(subscription.filters.filter { $0.search == nil }.map(\.shape)).filter {
      learned.refusedShapes[$0] != nil
    }
    guard !served.isEmpty else { return }
    for shape in served { learned.forget(.shape(shape)) }
    commands.append(.persistLearned(learned))
  }
}
