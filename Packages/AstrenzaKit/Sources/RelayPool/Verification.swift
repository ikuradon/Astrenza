import NostrCrypto
import NostrKit
import StoreCore

/// Verifies events once even when several relays send them (decision 0002, "Transport"), in parallel across cores.
///
/// - An id verified before (in this batch or an earlier one, while remembered) is a duplicate and is not verified
///   again; the remembered verified event stands for it.
/// - Within a batch, copies of one id are deduplicated only after verification (M2b-4 review): the first copy is
///   verified; if it fails, the next copy is, and so on, so a forged copy that arrives first cannot hide the genuine
///   one. Copies after the one that verified are duplicates.
/// - Every event is verified; there is no sampling.
struct VerificationCache {
  enum Outcome: Hashable, Sendable {
    /// Verified now.
    case verified(VerifiedEvent)
    /// The same id verified before (now or earlier); not verified again.
    case duplicate(VerifiedEvent)
    case rejected(EventVerificationResult)
  }

  let capacity: Int
  private var known: [EventID: VerifiedEvent] = [:]
  /// Insertion order, for forgetting the oldest when full.
  private var order: [EventID] = []
  private var head = 0
  /// Signature checks run so far (for tests: each event once).
  private(set) var verifications = 0

  init(capacity: Int) {
    self.capacity = max(1, capacity)
  }

  mutating func verify(_ events: [Event]) async -> [Outcome] {
    var outcomes = [Outcome?](repeating: nil, count: events.count)
    // Copies of each id not known before, in order.
    var copies: [EventID: [Int]] = [:]
    var ids: [EventID] = []
    for (index, event) in events.enumerated() {
      if let verified = known[event.id] {
        outcomes[index] = .duplicate(verified)
      } else {
        if copies[event.id] == nil { ids.append(event.id) }
        copies[event.id, default: []].append(index)
      }
    }
    var round = 0
    var unresolved = ids
    while !unresolved.isEmpty {
      let candidates = unresolved.compactMap { id in copies[id].flatMap { round < $0.count ? $0[round] : nil } }
      let results = await Self.check(candidates.map { events[$0] })
      verifications += candidates.count
      var next: [EventID] = []
      for (index, result) in zip(candidates, results) {
        let id = events[index].id
        if let verified = result.verified {
          outcomes[index] = .verified(verified)
          remember(verified)
          // Later copies are duplicates; earlier ones already failed.
          for later in (copies[id] ?? []).dropFirst(round + 1) { outcomes[later] = .duplicate(verified) }
        } else {
          outcomes[index] = .rejected(result.failure)
          next.append(id)
        }
      }
      unresolved = next.filter { (copies[$0]?.count ?? 0) > round + 1 }
      round += 1
    }
    return outcomes.map { $0 ?? .rejected(.invalidSignature) }
  }

  private mutating func remember(_ event: VerifiedEvent) {
    guard known[event.id] == nil else { return }
    known[event.id] = event
    order.append(event.id)
    while known.count > capacity, head < order.count {
      known[order[head]] = nil
      head += 1
    }
    if head > capacity {
      order.removeFirst(head)
      head = 0
    }
  }

  struct Check: Sendable {
    let verified: VerifiedEvent?
    let failure: EventVerificationResult
  }

  /// Verifies in chunks on the global executor (off the main actor and off the pool's actor).
  static func check(_ events: [Event]) async -> [Check] {
    let chunk = 64
    guard events.count > chunk else { return events.map(check) }
    return await withTaskGroup(of: (Int, [Check]).self) { group in
      for start in stride(from: 0, to: events.count, by: chunk) {
        let slice = Array(events[start..<min(start + chunk, events.count)])
        group.addTask { (start, slice.map(check)) }
      }
      var results = [Check](repeating: Check(verified: nil, failure: .invalidSignature), count: events.count)
      for await (start, checks) in group {
        for (offset, check) in checks.enumerated() { results[start + offset] = check }
      }
      return results
    }
  }

  static func check(_ event: Event) -> Check {
    if let verified = VerifiedEvent(verifying: event) { return Check(verified: verified, failure: .valid) }
    // Only a failure is checked a second time, for its reason.
    return Check(verified: nil, failure: EventVerifier.verify(event))
  }
}
