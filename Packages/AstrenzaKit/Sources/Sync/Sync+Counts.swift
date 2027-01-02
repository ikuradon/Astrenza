import AstrenzaCore
import NostrKit
import RelayCore
import RelayPool
import SyncCore

/// The questions how much a relay has of something (`Sync.count`), by their request.
struct RelayCounts {
  struct Question {
    let relay: RelayURL
    let filter: Filter
    let waiter: CheckedContinuation<Int?, Never>
  }

  static let deadline: Interval = .seconds(10)
  /// Asked for one number, at most.
  static let relays = 3
  private static let prefix = "relay-count-"

  private(set) var open: [RequestID: Question] = [:]
  private var last = 0

  mutating func start(_ question: Question) -> RequestID {
    last += 1
    let id = RequestID(Self.prefix + String(last))
    open[id] = question
    return id
  }

  mutating func end(_ id: RequestID) -> Question? { open.removeValue(forKey: id) }
}

// How much relays say they have (NIP-45; docs/spec.md, "Post detail"): a number for what is too much to be fetched.
extension Sync {
  /// How many events match the filter, as that one of these relays says which has the most. Only those are asked that are
  /// connected already and say that they count; nil: none of them said a number. It is a stranger's word: nothing is
  /// decided by it, and a wrong one shows as a wrong number.
  public func count(_ filter: Filter, on relays: [RelayURL]) async -> Int? {
    let counting = relays.filter { state.relays[$0]?.counts == true }.prefix(RelayCounts.relays)
    return await withTaskGroup(of: Int?.self) { group in
      for relay in counting { group.addTask { await self.count(filter, on: relay) } }
      var most: Int?
      for await said in group { most = [most, said].compactMap(\.self).max() }
      return most
    }
  }

  private func count(_ filter: Filter, on relay: RelayURL) async -> Int? {
    guard !stopped else { return nil }
    return await withCheckedContinuation { waiter in
      let request = queryStreams.counts.start(.init(relay: relay, filter: filter, waiter: waiter))
      inbox.append(.query(.count(request)))
      track { [weak self] in await self?.pump() }
    }
  }

  func startCount(_ request: RequestID) async {
    guard let question = queryStreams.counts.open[request] else { return }
    let spec = RequestSpec(id: request, mode: .fetch, operation: .count, filters: [question.filter])
    guard sessions[question.relay] != nil, mayOpen(question.relay, for: .posts),
      await pool.submit(spec, to: key(question.relay)), !stopped
    else { return endCount(request, nil) }
    timers.schedule(.relayCount(request), at: now + RelayCounts.deadline)
  }

  func countFinished(_ request: RequestID, _ outcome: RequestOutcome) {
    guard case .counted(let result)? = outcome.ends.first else { return endCount(request, nil) }
    endCount(request, max(0, result.count))
  }

  func countExpired(_ request: RequestID) async {
    guard let question = queryStreams.counts.open[request] else { return }
    await pool.cancel(request, on: key(question.relay))
    endCount(request, nil)
  }

  /// With the sync, or with the session of this relay.
  func endCounts(on relay: RelayURL? = nil) {
    for (request, question) in queryStreams.counts.open where relay == nil || question.relay == relay {
      endCount(request, nil)
    }
  }

  private func endCount(_ request: RequestID, _ count: Int?) {
    timers.cancel(.relayCount(request))
    queryStreams.counts.end(request)?.waiter.resume(returning: count)
  }
}
