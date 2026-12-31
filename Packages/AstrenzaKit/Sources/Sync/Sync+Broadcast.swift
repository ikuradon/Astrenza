import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore

/// What a relay that was asked for a post said.
public enum PostCheck: Hashable, Sendable {
  case has
  /// It answered without the post.
  case lacks
  /// It did not answer, or could not be asked.
  case silent
}

/// The questions whether a relay has a post (`Sync.check`), by their request.
struct PostChecks {
  struct Check {
    let relay: RelayURL
    let post: EventID
    let kind: Int
    let waiter: CheckedContinuation<PostCheck, Never>
    var isFound = false
  }

  static let deadline: Interval = .seconds(10)
  private static let prefix = "post-check-"

  private(set) var open: [RequestID: Check] = [:]
  private var last = 0

  /// The request is or was one of these.
  static func asks(_ id: RequestID) -> Bool { id.raw.hasPrefix(prefix) }

  mutating func start(_ check: Check) -> RequestID {
    last += 1
    let id = RequestID(Self.prefix + String(last))
    open[id] = check
    return id
  }

  mutating func received(_ events: [Event], for id: RequestID) {
    if let post = open[id]?.post, events.contains(where: { $0.id == post }) { open[id]?.isFound = true }
  }

  mutating func end(_ id: RequestID) -> Check? { open.removeValue(forKey: id) }
}

// How a post went out, and sending it on (docs/spec.md, "How a post went out"; decision 0002, "Outbox"): what came of an
// event stays when the outbox is done with it, and an event that is out already goes through the same outbox to further
// relays, as it was signed.
extension Sync {
  /// Sends a stored post to these relays, `Broadcast.relayLimit` at most, also to one that took it before: relays lose
  /// posts. A protected one of the account's (NIP-70) goes to its write relays alone. Nothing is signed: the relays get
  /// the very JSON the post came with, whoever wrote it. Goes on in later runs like what the account wrote. A relay that
  /// wants AUTH gets it only where the app gives it anyway. `state.outbox` shows where it goes before this returns.
  public func broadcast(_ id: EventID, to relays: [RelayURL]) async throws {
    try await outboxCall { .broadcast(id, relays, call: $0) }
  }

  func broadcast(_ id: EventID, to picked: [RelayURL], call: Int) async {
    outboxWork.running = call
    defer { outboxWork.running = nil }
    await restoreOutbox()
    do throws(PublishError) {
      if let entry = outbox.entries[id] {
        try mayBroadcast(entry.event)
        let relays = try relays(picked, for: entry.event)
        await feedOutbox(.broadcast(id, relays))
        publish()
        return answer(call)
      }
      guard let event = try? store.event(id: id), let verified = VerifiedEvent(verifying: event) else { throw .notHere }
      try mayBroadcast(event)
      let relays = try relays(picked, for: event)
      guard !stopped else { throw .stopped }
      // With what is known of the relays it went to before: the count goes on from there.
      var entry = OutboxEntry(
        event: event, createdAt: unixNow, relays: state.deliveries[id]?.relays ?? [], isPlanned: true,
        account: account, isBroadcast: true)
      entry.add(relays, at: unixNow)
      do { try await writer.store(verified, outbox: entry, dropping: []) } catch { throw .storeFailed("\(error)") }
      await feedOutbox(.added(entry))
      publish()
      answer(call)
    } catch {
      answer(call, .failure(error))
    }
  }

  private func relays(_ picked: [RelayURL], for event: Event) throws(PublishError) -> [RelayURL] {
    let relays = Broadcast.relays(picked, for: event, own: event.isProtected ? writeRelays() : [])
    guard !relays.isEmpty else { throw .noRelay }
    return relays
  }

  /// The store keeps a post its author deleted, and only the lists leave it out.
  private func mayBroadcast(_ event: Event) throws(PublishError) {
    guard Broadcast.allows(event, by: account) else { throw .notForBroadcast }
    guard !event.hasEnded(at: unixNow) else { throw .ended }
    let deletions = Filter(authors: [event.pubkey], kinds: [5], tagValues: ["e": [event.id.hex]], limit: 1)
    do {
      guard try store.events(matching: deletions).isEmpty else { throw PublishError.deleted }
    } catch let error as PublishError {
      throw error
    } catch {
      throw .storeFailed("\(error)")
    }
  }

  // MARK: - What came of it

  /// Only what a list shows as a post is kept: nobody asks where a reaction or a follow list got to.
  func finished(_ entry: OutboxEntry) async {
    if entry.isBroadcast || entry.event.kind == 1 {
      await keep(Delivery(id: entry.id, relays: entry.relays, endedAt: unixNow))
    } else {
      try? await writer.removeOutbox(entry.id)
    }
  }

  private func keep(_ delivery: Delivery) async {
    try? await writer.keep(delivery, account: account)
    state.deliveries[delivery.id] = delivery
    if state.deliveries.count > Delivery.limit,
      let oldest = state.deliveries.values.min(by: { ($0.endedAt, $0.id) < ($1.endedAt, $1.id) })
    {
      state.deliveries[oldest.id] = nil
    }
  }

  /// The relays that may hold what a deletion request names, as they took it when it was sent.
  func deliveredHolders(namedBy event: Event) -> [RelayURL] {
    guard event.kind == 5 else { return [] }
    return event.tags(named: "e").compactMap { $0.value.flatMap(EventID.init(hex:)) }
      .flatMap { state.deliveries[$0]?.relays ?? [] }.filter(\.mayHold).map(\.relay)
  }

  // MARK: - Asking the relays

  /// Asks the relay for the stored post by its id. Nil: it was not asked, for it may not be read ("My relays only").
  public func check(_ id: EventID, on relay: RelayURL) async -> PostCheck? {
    guard !stopped, mayOpen(relay, for: .posts), let kind = (try? store.event(id: id))?.kind else { return nil }
    return await withCheckedContinuation { waiter in
      let request = outboxWork.checks.start(PostChecks.Check(relay: relay, post: id, kind: kind, waiter: waiter))
      inbox.append(.outbox(.check(request)))
      track { [weak self] in await self?.pump() }
    }
  }

  func startCheck(_ request: RequestID) async {
    guard let check = outboxWork.checks.open[request] else { return }
    let spec = RequestSpec(
      id: request, mode: .fetch, filters: [Filter(ids: [check.post], kinds: [check.kind], limit: 1)])
    guard await ensureQuerySession(check.relay), await pool.submit(spec, to: key(check.relay)), !stopped else {
      return endCheck(request, isAnswered: false)
    }
    timers.schedule(.postCheck(request), at: now + PostChecks.deadline)
  }

  /// A relay that has the post counts among those that took it, also when it did not say so then.
  func checkFinished(_ request: RequestID, isAnswered: Bool) async {
    if let check = outboxWork.checks.open[request], check.isFound {
      if outbox.entries[check.post] != nil {
        await feedOutbox(.answered(check.relay, check.post, accepted: true, reason: RelayReason("")))
      } else if var delivery = state.deliveries[check.post],
        let index = delivery.relays.firstIndex(where: { $0.relay == check.relay && $0.progress != .taken })
      {
        delivery.relays[index] = OutboxRelay(relay: check.relay, progress: .taken, mayHold: true)
        await keep(delivery)
      }
    }
    endCheck(request, isAnswered: isAnswered)
    await releaseQuerySessions()
  }

  func checkExpired(_ request: RequestID) async {
    guard let check = outboxWork.checks.open[request] else { return }
    await pool.cancel(request, on: key(check.relay))
    await checkFinished(request, isAnswered: false)
  }

  func endCheck(_ request: RequestID, isAnswered: Bool) {
    timers.cancel(.postCheck(request))
    guard let check = outboxWork.checks.end(request) else { return }
    check.waiter.resume(returning: check.isFound ? .has : isAnswered ? .lacks : .silent)
  }
}
