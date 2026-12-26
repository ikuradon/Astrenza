import NostrCrypto
import NostrKit
import RelayCore
import StoreCore
import Synchronization

/// What the pool hands on, in the order its sessions produced it.
enum PipelineItem: Sendable {
  case event(SessionKey, RequestID, Event)
  case output(PoolEvent)
  case persist(RelayURL, PersistedLearnedLimits)
}

/// The ordered path from the pool to the store and the output, off the pool's actor (decision 0002, plan 4.1). The pool
/// enqueues synchronously (so it never suspends between an input and its commands); one consumer takes everything
/// queued at once, verifies consecutive events as one batch, writes them to the store, and reports them before the
/// items that followed them.
final class IngestPipeline: Sendable {
  struct State {
    var buffer: [PipelineItem] = []
    var enqueued = 0
    var processed = 0
    var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    var verifications = 0
  }

  /// Shared with the consumer task, which must not keep the pipeline itself alive.
  final class Shared: Sendable {
    let state = Mutex(State())
  }

  private let shared = Shared()
  private let wakeUps: AsyncStream<Void>.Continuation

  init(
    output: any RelayPoolOutput, store: (any PoolEventStore)?, persistence: (any LearnedLimitsPersistence)?,
    batchLimit: Int, cacheCapacity: Int, meter: DataUseMeter? = nil
  ) {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    wakeUps = continuation
    let shared = shared
    Task {
      var worker = IngestWorker(
        output: output, store: store, persistence: persistence, batchLimit: batchLimit,
        cache: VerificationCache(capacity: cacheCapacity), meter: meter)
      for await _ in stream {
        while let items = shared.take() {
          await worker.process(items)
          shared.processed(items.count, verifications: worker.cache.verifications)
        }
      }
    }
  }

  deinit {
    wakeUps.finish()
  }

  func enqueue(_ item: PipelineItem) {
    shared.state.withLock { state in
      state.buffer.append(item)
      state.enqueued += 1
    }
    wakeUps.yield()
  }

  /// Returns when everything enqueued before the call has been reported.
  func waitUntilIdle() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      shared.state.withLock { state in
        if state.processed >= state.enqueued {
          continuation.resume()
        } else {
          state.waiters.append((state.enqueued, continuation))
        }
      }
    }
  }

  /// Signature checks run so far.
  var verifications: Int { shared.state.withLock { $0.verifications } }
}

extension IngestPipeline.Shared {
  /// Everything queued, or nil when nothing is.
  func take() -> [PipelineItem]? {
    state.withLock { state in
      guard !state.buffer.isEmpty else { return nil }
      defer { state.buffer = [] }
      return state.buffer
    }
  }

  func processed(_ count: Int, verifications: Int) {
    state.withLock { state in
      state.processed += count
      state.verifications = verifications
      let done = state.processed
      for waiter in state.waiters where waiter.target <= done { waiter.continuation.resume() }
      state.waiters.removeAll { $0.target <= done }
    }
  }
}

/// One event of a verification batch and where it goes.
struct BatchItem {
  let key: SessionKey
  let request: RequestID
  let event: Event
}

/// What one relay sent of a batch, in order, and the request each event answers.
private struct RelayBatch {
  let relay: RelayURL
  var events: [VerifiedEvent]
  var requests: [RequestID]
}

/// The consumer's state: only the pipeline's one task touches it.
struct IngestWorker {
  let output: any RelayPoolOutput
  let store: (any PoolEventStore)?
  let persistence: (any LearnedLimitsPersistence)?
  let batchLimit: Int
  var cache: VerificationCache
  let meter: DataUseMeter?

  mutating func process(_ items: [PipelineItem]) async {
    var reports: [PoolEvent] = []
    var index = 0
    while index < items.count {
      switch items[index] {
      case .event:
        var batch: [BatchItem] = []
        while index < items.count, batch.count < batchLimit, case .event(let key, let id, let event) = items[index] {
          batch.append(BatchItem(key: key, request: id, event: event))
          index += 1
        }
        reports += await ingest(batch)
        continue
      case .output(let event): reports.append(event)
      case .persist(let relay, let limits): await persistence?.save(limits, relay: relay)
      }
      index += 1
    }
    if !reports.isEmpty { await output.receive(reports) }
  }

  /// Verifies a batch, stores what verified (per relay, in order), and reports it grouped by session and request.
  private mutating func ingest(_ batch: [BatchItem]) async -> [PoolEvent] {
    let outcomes = await cache.verify(batch.map(\.event))
    var reports = ReportBuilder()
    var perRelay: [RelayBatch] = []
    for (item, outcome) in zip(batch, outcomes) {
      let key = item.key
      switch outcome {
      case .verified(let verified), .duplicate(let verified):
        if store == nil {
          // Nobody keeps these: new is what no relay had sent yet.
          let isNew = if case .verified = outcome { true } else { false }
          count(1, new: isNew ? 1 : 0, from: key.relay)
        }
        reports.add(verified, key: key, request: item.request)
        if perRelay.last?.relay == key.relay {
          perRelay[perRelay.count - 1].events.append(verified)
          perRelay[perRelay.count - 1].requests.append(item.request)
        } else {
          perRelay.append(RelayBatch(relay: key.relay, events: [verified], requests: [item.request]))
        }
      case .rejected(let result):
        reports.add(.rejected(key, item.request, item.event.id, result))
      }
    }
    var failures: [PoolEvent] = []
    if let store {
      for batch in perRelay {
        let (relay, events) = (batch.relay, batch.events)
        do {
          count(events.count, new: try await store.store(events, from: relay, for: batch.requests), from: relay)
        } catch {
          count(events.count, new: 0, from: relay)
          failures.append(.storeFailed(relay, events.map(\.id), "\(error)"))
        }
      }
    }
    return failures + reports.finish()
  }

  private func count(_ events: Int, new: Int, from relay: RelayURL) {
    meter?.count(.relay(relay)) {
      $0.events += Int64(events)
      $0.newEvents += Int64(new)
    }
  }
}

/// Groups consecutive events of one session and request into one report.
struct ReportBuilder {
  private var reports: [PoolEvent] = []
  private struct Pending {
    let key: SessionKey
    let request: RequestID
    var events: [VerifiedEvent]
  }

  private var pending: Pending?

  mutating func add(_ event: VerifiedEvent, key: SessionKey, request: RequestID) {
    if let current = pending, current.key == key, current.request == request {
      pending?.events.append(event)
    } else {
      flush()
      pending = Pending(key: key, request: request, events: [event])
    }
  }

  mutating func add(_ report: PoolEvent) {
    flush()
    reports.append(report)
  }

  private mutating func flush() {
    guard let current = pending else { return }
    reports.append(.events(current.key, current.request, current.events))
    pending = nil
  }

  mutating func finish() -> [PoolEvent] {
    flush()
    return reports
  }
}
