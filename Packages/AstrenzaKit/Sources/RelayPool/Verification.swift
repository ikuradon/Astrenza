import NostrCrypto
import NostrKit
import StoreCore

/// Verifies events once even when several relays send them (decision 0002, "Transport"), in parallel across cores.
///
/// - The cache remembers only the signature proof (`VerifiedSignature`, id and sig) of verified events, bounded by count
///   whatever the events' size. Id and signature are hex strings (192 characters, the key and the proof share the id's
///   storage); with the table and the order list that is about 450 bytes an entry, about 23 MB at the default 50k
///   (measured with malloc statistics). A proof comes only from a verified event. A copy whose id is remembered is
///   accepted without a Schnorr check only when it carries the proof's signature and its own fields recompute to its
///   id (`VerifiedEvent(_:proof:)`); the copy itself is used, never a remembered event, so a request only ever sees
///   fields its filter was checked against. Any other copy is verified in full.
/// - Within a batch, copies of one id are deduplicated only after verification (M2b-4 review): the first copy is
///   verified; if it fails, the next copy is, and so on, so a forged copy that arrives first cannot hide the genuine
///   one.
/// - Every event is verified, in full or by its known signature; there is no sampling.
struct VerificationCache {
  enum Outcome: Hashable, Sendable {
    /// Verified now.
    case verified(VerifiedEvent)
    /// This copy carries a signature verified before (now or earlier) and its fields recompute to its id: accepted
    /// without a second Schnorr check.
    case duplicate(VerifiedEvent)
    case rejected(EventVerificationResult)
  }

  let capacity: Int
  private var known: [EventID: VerifiedSignature] = [:]
  /// Insertion order, for forgetting the oldest when full.
  private var order: [EventID] = []
  private var head = 0
  /// Schnorr checks run so far (for tests: each event once).
  private(set) var verifications = 0

  init(capacity: Int) {
    self.capacity = max(1, capacity)
  }

  /// Ids remembered now (never more than `capacity`).
  var rememberedCount: Int { known.count }

  mutating func verify(_ events: [Event]) async -> [Outcome] {
    var outcomes = [Outcome?](repeating: nil, count: events.count)
    // Copies of each id still to decide, in order.
    var copies: [EventID: ArraySlice<Int>] = [:]
    var ids: [EventID] = []
    for (index, event) in events.enumerated() {
      if copies[event.id] == nil { ids.append(event.id) }
      copies[event.id, default: []].append(index)
    }
    while true {
      // Copies with a known signature are decided now; the first other copy of each id is verified in full.
      var candidates: [Int] = []
      for id in ids {
        while let index = copies[id]?.first {
          copies[id] = copies[id]?.dropFirst()
          if let proof = known[id], let copy = VerifiedEvent(events[index], proof: proof) {
            outcomes[index] = .duplicate(copy)
          } else {
            candidates.append(index)
            break
          }
        }
      }
      guard !candidates.isEmpty else { break }
      let results = await Self.check(candidates.map { events[$0] })
      verifications += candidates.count
      for (index, result) in zip(candidates, results) {
        if let verified = result.verified {
          outcomes[index] = .verified(verified)
          remember(verified)
        } else {
          outcomes[index] = .rejected(result.failure)
        }
      }
    }
    return outcomes.map { $0 ?? .rejected(.invalidSignature) }
  }

  private mutating func remember(_ event: VerifiedEvent) {
    guard known[event.id] == nil else { return }
    known[event.id] = event.signatureProof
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
