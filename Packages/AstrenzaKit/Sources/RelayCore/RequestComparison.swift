import AstrenzaCore
import NostrCrypto
import NostrKit

/// A comparison with the relay (NIP-77) as one request (`RequestOperation.compare`): both sides find out which matching
/// events the other one lacks, then the ones missing here are asked for by their ids with REQs of the same subscription.
/// To whoever asked it is a fetch that leaves out what is known, and it ends as `ChunkEnd.compared`, or as a fetch that
/// failed does: then they ask with a REQ.
///
/// What the relay names is a claim. Its number is bounded, so are the messages; an event counts only when it was asked
/// for and the filter admits it; and a relay that does not send most of what it named said nothing.
struct Comparison: Hashable, Sendable {
  /// Ids the relay may name, and messages it may send before all is said.
  static let mostMissing = 5000
  static let mostRounds = 20
  /// Ids asked for at a time.
  static let batch = 500

  let own: Negentropy
  let known: [Negentropy.Item]
  private var rounds = 0
  private var lacking: Set<EventID> = []
  private var missing: Set<EventID> = []
  /// Named by the relay and not asked for yet.
  private var left: [EventID] = []
  /// Asked for and not here yet. Nil: the sets are still compared.
  private(set) var asked: Set<EventID>?
  private var claimed = 0
  private var sent = 0
  /// The date of the oldest event that came.
  private var oldest = Int64.max

  init(known: [Negentropy.Item], frameLimit: Int) {
    (own, self.known) = (Negentropy(known, frameLimit: frameLimit), known)
  }

  /// What the relay has of the known ones.
  private var held: [Negentropy.Item] { known.filter { !lacking.contains($0.id) } }

  /// How it ends once everything came.
  ///
  /// A relay may compare its newest events alone, as many as it sends for a REQ, and say nothing of the others. So its
  /// word is good down to the oldest event it spoke of. When something older is known here, or nothing at all, whoever
  /// asked has to ask for the rest with a REQ, which is paged past such a limit.
  var end: ChunkEnd {
    let held = held
    let spokeOf = min(oldest, held.map(\.createdAt).min() ?? .max)
    let isWhole = known.map(\.createdAt).min().map { spokeOf <= $0 } ?? false
    return .compared(held: held.map(\.id), rest: isWhole ? nil : spokeOf)
  }

  /// The answer to a message of the relay's: nil when all is said.
  mutating func answer(_ message: String) throws(Negentropy.Nonsense) -> [UInt8]? {
    rounds += 1
    guard let bytes = Hex.decode(message), rounds <= Self.mostRounds else { throw Negentropy.Nonsense() }
    let step = try own.answer(bytes)
    lacking.formUnion(step.lacking)
    missing.formUnion(step.missing)
    guard missing.count <= Self.mostMissing else { throw Negentropy.Nonsense() }
    if step.reply == nil { left = missing.sorted() }
    return step.reply
  }

  /// The next ids to ask for. Empty: nothing is missing any more.
  mutating func nextBatch(_ size: Int) -> [EventID] {
    let batch = Array(left.prefix(size))
    left.removeFirst(batch.count)
    (asked, claimed) = (Set(batch), claimed + batch.count)
    return batch
  }

  /// An event came: false when it was not asked for, or came before.
  mutating func takes(_ event: Event) -> Bool {
    guard asked?.remove(event.id) != nil else { return false }
    (sent, oldest) = (sent + 1, min(oldest, event.createdAt))
    return true
  }

  /// Some are missing at every honest relay: they ended, or were deleted meanwhile.
  var isHonest: Bool { sent * 2 >= claimed }
}

extension RequestMachine {
  /// Begins anew each time it is sent.
  mutating func beginComparison(_ subscription: Subscription, _ commands: inout [RequestCommand]) {
    // Two digits a byte, and some room around them. What is not advertised is what many relays take at most.
    let frame = limits.maxMessageLength.map { ($0 - 200) / 2 } ?? 60_000
    let known = requests[subscription.request]?.spec.known ?? []
    let comparison = Comparison(known: known, frameLimit: frame)
    subscriptions[subscription.id]?.comparison = comparison
    commands.append(
      .send(
        .negOpen(
          subscriptionID: subscription.id, filter: subscription.filters.first ?? Filter(),
          initialMessage: Hex.encode(comparison.own.opening()))))
  }

  mutating func receivedComparison(
    _ id: String, _ message: String, now: Instant, _ commands: inout [RequestCommand]
  ) {
    guard var comparison = comparing(id), comparison.asked == nil else { return }
    subscriptions[id]?.answered = true
    do throws(Negentropy.Nonsense) {
      let reply = try comparison.answer(message)
      subscriptions[id]?.comparison = comparison
      if let reply {
        commands.append(.send(.negMsg(subscriptionID: id, message: Hex.encode(reply))))
        commands.append(.schedule(.eoseIdle(subscriptionID: id), at: now + config.eoseIdleTimeout))
      } else {
        commands.append(.send(.negClose(subscriptionID: id)))
        askForMissing(id, now: now, &commands)
      }
    } catch {
      endComparison(id, .refused("no comparison: what the relay said makes no sense"), &commands)
    }
  }

  /// Everything the relay sent of a batch is here.
  mutating func batchEnded(_ id: String, now: Instant, _ commands: inout [RequestCommand]) {
    guard let comparison = comparing(id), comparison.asked != nil else { return }
    guard comparison.isHonest else {
      return endComparison(id, .refused("no comparison: the relay did not send what it named"), &commands)
    }
    commands.append(.send(.close(subscriptionID: id)))
    askForMissing(id, now: now, &commands)
  }

  /// The relay refused, or cannot do it. That says nothing of its REQs, but for one thing: it wants fewer messages.
  mutating func comparisonRefused(
    _ id: String, _ reason: RelayReason, now: Instant, _ commands: inout [RequestCommand]
  ) {
    guard comparing(id) != nil else { return }
    if reason.prefix == .rateLimited {
      _ = rateDelay(RequestOperation.req.rawValue, reason: reason, now: now, &commands)
    }
    commands.append(.diagnostic(.closed(subscriptionID: id, reason)))
    commands.append(.cancel(.eoseIdle(subscriptionID: id)))
    end(id, .closed(reason), &commands)
  }

  /// How the subscription is given up, as far as it got.
  func closing(_ subscription: Subscription) -> ClientMessage? {
    switch subscription.operation {
    case .count: nil
    case .compare where subscription.comparison?.asked == nil: .negClose(subscriptionID: subscription.id)
    case .compare, .req: .close(subscriptionID: subscription.id)
    }
  }

  private func comparing(_ id: String) -> Comparison? {
    guard let subscription = subscriptions[id], subscription.phase == .active else { return nil }
    return subscription.comparison
  }

  private mutating func askForMissing(_ id: String, now: Instant, _ commands: inout [RequestCommand]) {
    // Quotes, a comma and 64 digits for each id.
    let fits = limits.maxMessageLength.map { max(1, ($0 - 400) / 67) } ?? .max
    let size = min(Comparison.batch, limits.maxLimit ?? .max, fits)
    guard let batch = subscriptions[id]?.comparison?.nextBatch(size), let comparison = comparing(id) else { return }
    guard !batch.isEmpty else {
      commands.append(.cancel(.eoseIdle(subscriptionID: id)))
      return end(id, comparison.end, &commands)
    }
    let filter = Filter(ids: batch, kinds: subscriptions[id]?.filters.first?.kinds, limit: batch.count)
    commands.append(.send(.req(subscriptionID: id, filters: [filter])))
    commands.append(.schedule(.eoseIdle(subscriptionID: id), at: now + config.eoseIdleTimeout))
  }

  private mutating func endComparison(_ id: String, _ how: ChunkEnd, _ commands: inout [RequestCommand]) {
    closeIfActive(id, &commands)
    end(id, how, &commands)
  }
}
