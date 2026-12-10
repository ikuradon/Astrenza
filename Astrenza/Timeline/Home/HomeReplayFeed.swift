// Debug builds only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  import Foundation
  import HomeTimeline
  import NostrKit
  import RelayCore
  import StoreCore
  import Synchronization
  import TimelineSpikeKit

  /// The replay mode's store: an `InMemoryStore` behind a lock. Every event is verified before it is stored, the way
  /// the sync stores what relays sent, so the replay shows only signed events. Nothing is written to disk.
  final class HomeReplayStore: EventStore, Sendable {
    enum Failure: Error, Equatable {
      /// The event's id or signature did not verify.
      case unverified(String)
      /// The trace's batch held an event this store did not insert: the trace does not match its own store.
      case notInserted(String)
      /// The trace's batch `batch` holds the event `event`, which the store would not insert where playback stores it
      /// (already stored by the first page, an earlier batch or an earlier gap load, or older than the stored event of
      /// its replaceable key): found at set-up (`HomeReplayFeed.init`), before any phase runs.
      case notInsertable(event: String, batch: String)
    }

    private let base: Mutex<InMemoryStore>

    init(_ base: InMemoryStore = InMemoryStore()) {
      self.base = Mutex(base)
    }

    /// What the store held before the sync started.
    func preload(_ events: [Event]) throws(Failure) {
      _ = try insertVerified(events)
    }

    /// One batch the world loop's store inserted; this store must insert every event of it too.
    func add(_ events: [Event]) throws(Failure) {
      let inserted = Set(try insertVerified(events).inserted)
      if let missing = events.first(where: { !inserted.contains($0.id) }) { throw .notInserted(missing.id.hex) }
    }

    /// Checks every event's id and signature without storing it.
    static func verify(_ events: [Event]) throws(Failure) {
      _ = try verified(events)
    }

    static func verified(_ events: [Event]) throws(Failure) -> [VerifiedEvent] {
      var verified: [VerifiedEvent] = []
      for event in events {
        guard let checked = VerifiedEvent(verifying: event) else { throw .unverified(event.id.hex) }
        verified.append(checked)
      }
      return verified
    }

    private func insertVerified(_ events: [Event]) throws(Failure) -> InsertResult {
      let verified = try Self.verified(events)
      return base.withLock { $0.insert(verified, from: nil) }
    }

    func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult {
      base.withLock { $0.insert(events, from: relay) }
    }

    func events(matching filter: Filter) throws -> [Event] { base.withLock { $0.events(matching: filter) } }
    func event(id: EventID) throws -> Event? { base.withLock { $0.event(id: id) } }
    func relays(seen id: EventID) throws -> Set<RelayURL> { base.withLock { $0.relays(seen: id) } }
  }

  /// One batch of a replayed trace: the events the store inserted at `at` virtual milliseconds, with the context
  /// `HomeFeed` read for them.
  struct HomeReplayBatch: Sendable {
    let at: Int64
    let events: [Event]
    let context: [Event]
  }

  /// A replayed gap load (UX-3): the batches the sync's fill stored, each with its context, why it failed or stalled,
  /// and the sync's gaps after it.
  struct HomeReplayFill: Sendable {
    let range: ClosedRange<Int64>
    let batches: [HomeReplayBatch]
    let failure: HomeGapFailure?
    let gapsAfter: [ClosedRange<Int64>]
  }

  /// Replays a `HomeReplayTrace` the way the app's sync feeds the home timeline (`HomeTimelineModel`). The store
  /// starts with the trace's initial events and `HomeFeed` reads the first page from it. Each later batch goes into
  /// the store, and `HomeFeed` reads its context off the main actor. The caller (the replay harness, or the unit test
  /// that pins the replay) hands both to the home source. It creates no account session, opens no database, reads no
  /// keychain and writes no defaults. Calls must not overlap: one caller awaits each in turn.
  actor HomeReplayFeed {
    nonisolated let authors: [PublicKey]
    nonisolated let duration: Int64
    /// Batches in the trace.
    nonisolated let batchCount: Int
    /// The sync's gaps at each frame where they changed, and the gap loads recorded after the plan (UX-3).
    nonisolated let gapFrames: [(at: Int64, gaps: [ClosedRange<Int64>])]
    nonisolated let fills: [HomeReplayTrace.Fill]
    private let frames: [(at: Int64, events: [Event])]
    private let store: HomeReplayStore
    private let feed: HomeFeed
    private var next = 0
    private var reading = false
    /// Gap loads delivered so far.
    private(set) var delivered = 0

    /// The outcome of opening a seed's trace file.
    enum Opened {
      case feed(HomeReplayFeed)
      /// Why the trace cannot be replayed (the replay reports it as the seed's set-up failure).
      case problem(String)
    }

    /// Reads the seed's trace from `directory` and opens its feed. A file larger than `byteBudget` (checked before it is
    /// decoded), a file that cannot be read or decoded, a trace of
    /// another seed, times or gaps out of bounds (`HomeReplayTrace.checkTimes()`, `checkGaps()`), a gap load's event
    /// outside its gap, and an event that does not parse or verify are each a problem, never a trap. Every event is
    /// verified here, the scheduled batches' and the gap loads' included, and the whole trace is inserted once in the
    /// order playback stores it, so an unverified trace, or one with an event playback would not insert, fails at
    /// set-up, before any phase runs.
    nonisolated static func open(seed: UInt64, directory: String, byteBudget: Int = maximumTraceBytes) -> Opened {
      let url = URL(fileURLWithPath: directory, isDirectory: true)
        .appendingPathComponent(HomeReplayTrace.fileName(seed: seed))
      do {
        guard let data = try read(url, byteBudget: byteBudget) else {
          return .problem("the trace for seed \(seed) is larger than \(byteBudget) bytes")
        }
        let trace = try JSONDecoder().decode(HomeReplayTrace.self, from: data)
        guard trace.seed == seed else { return .problem("the trace for seed \(seed) holds seed \(trace.seed)") }
        return .feed(try HomeReplayFeed(trace.decoded()))
      } catch {
        return .problem("the trace for seed \(seed) could not be read: \(error)")
      }
    }

    /// The largest trace file the replay reads (32 MiB): far above what the recorder writes (well under 2 MB a seed),
    /// and small enough that decoding it stays bounded. A larger file is the seed's set-up problem.
    static let maximumTraceBytes = 32 * 1024 * 1024

    /// The file's bytes, read only up to one byte past `byteBudget`: `nil` when the file is larger, before anything of
    /// it is decoded.
    private nonisolated static func read(_ url: URL, byteBudget: Int) throws -> Data? {
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      let data = try handle.read(upToCount: byteBudget + 1) ?? Data()
      return data.count > byteBudget ? nil : data
    }

    init(_ trace: HomeReplayTrace.Decoded) throws(HomeReplayStore.Failure) {
      authors = trace.authors
      duration = trace.duration
      frames = trace.frames
      batchCount = trace.frames.count
      gapFrames = trace.gapFrames
      fills = trace.fills
      // Every event is verified now, and the whole trace is inserted once into a scratch store in the order playback
      // stores it: the first page, every batch, then the gap loads in order (playback delivers a load only after every
      // batch, and the loads in their order). An event playback would not insert fails here, at set-up.
      var scratch = InMemoryStore()
      _ = scratch.insert(try HomeReplayStore.verified(trace.initial), from: nil)
      store = HomeReplayStore(scratch)
      for (index, frame) in trace.frames.enumerated() {
        try Self.insert(frame.events, into: &scratch, batch: "batch \(index)")
      }
      for (index, fill) in trace.fills.enumerated() {
        for (number, batch) in fill.batches.enumerated() {
          try Self.insert(batch, into: &scratch, batch: "gap load \(index) batch \(number)")
        }
      }
      feed = HomeFeed(store: store, authors: trace.authors)
    }

    /// Inserts a batch into the set-up's scratch store; every event of it must be inserted, as `HomeReplayStore.add`
    /// requires in playback.
    private static func insert(
      _ events: [Event], into scratch: inout InMemoryStore, batch: String
    ) throws(HomeReplayStore.Failure) {
      let inserted = Set(scratch.insert(try HomeReplayStore.verified(events), from: nil).inserted)
      if let missing = events.first(where: { !inserted.contains($0.id) }) {
        throw .notInsertable(event: missing.id.hex, batch: batch)
      }
    }

    func firstPage() async throws -> HomeStorePage {
      try await feed.firstPage()
    }

    /// Batches replayed so far.
    var replayed: Int { next }

    /// The virtual time of the next batch, or `nil` when every batch was replayed.
    var nextBatchTime: Int64? { next < frames.count ? frames[next].at : nil }

    /// The first page of a relaunch that restores `saved`, as the app's launch reads it (`HomeFeed`, the position from
    /// a position store): the in-process relaunch of the replay's restore phase.
    func restoringFirstPage(_ saved: HomeSavedPosition) async throws -> (page: HomeStorePage, restore: HomeRestore?) {
      try await HomeFeed(store: store, authors: authors, positions: MemoryHomePosition(saved)).restoringFirstPage()
    }

    /// The next recorded load of the gap row whose range starts at `lowerBound`, its batches stored and read with their
    /// context, as the sync's fill stores them; `nil` when no load of that row is left. Only a tap on that row asks.
    func fill(lowerBound: Int64) async throws -> HomeReplayFill? {
      precondition(!reading, "HomeReplayFeed: overlapping reads")
      guard delivered < fills.count, fills[delivered].range.lowerBound == lowerBound else { return nil }
      reading = true
      defer { reading = false }
      let fill = fills[delivered]
      delivered += 1
      var batches: [HomeReplayBatch] = []
      for events in fill.batches {
        try store.add(events)
        batches.append(HomeReplayBatch(at: -1, events: events, context: try await feed.context(for: events)))
      }
      return HomeReplayFill(range: fill.range, batches: batches, failure: fill.failure, gapsAfter: fill.gapsAfter)
    }

    /// The batches due by `milliseconds`, in order, each stored and read with its context.
    func batches(through milliseconds: Int64) async throws -> [HomeReplayBatch] {
      precondition(!reading, "HomeReplayFeed: overlapping reads")
      reading = true
      defer { reading = false }
      var batches: [HomeReplayBatch] = []
      while next < frames.count, frames[next].at <= milliseconds {
        let frame = frames[next]
        next += 1
        try store.add(frame.events)
        let context = try await feed.context(for: frame.events)
        batches.append(HomeReplayBatch(at: frame.at, events: frame.events, context: context))
      }
      return batches
    }
  }

  extension HomeTimelineSource {
    /// A replayed gap load reaches the source as the app's does (`HomeTimelineModel`): the batches the fill stored, then
    /// the load's end, with its failure and the sync's gaps after it.
    func receiveReplayed(_ fill: HomeReplayFill, for id: TimelineRowID) {
      for batch in fill.batches { receive(batch.events, context: batch.context) }
      gapLoadEnded(id, failure: fill.failure.map(HomeGapReason.text), gaps: fill.gapsAfter)
    }
  }

  /// The replay's virtual clock. A decoded trace keeps its times within `HomeReplayTrace.maximumDuration`; the
  /// arithmetic saturates as well, so no time it is given can trap it.
  enum HomeReplayClock {
    /// The virtual time `steps` frame steps after `time`, at most `end`.
    static func advance(_ time: Int64, by steps: Int, upTo end: Int64) -> Int64 {
      guard steps > 0 else { return min(time, end) }
      let (span, spanOverflow) = Int64(steps).multipliedReportingOverflow(by: HomeReplayTrace.frameStep)
      let (target, overflow) = time.addingReportingOverflow(span)
      return spanOverflow || overflow ? end : min(target, end)
    }

    /// The frame steps from `time` that reach `next`: rounded up, at least one.
    static func steps(from time: Int64, to next: Int64) -> Int {
      let (gap, overflow) = next.subtractingReportingOverflow(time)
      if overflow { return next > time ? Int.max : 1 }
      guard gap > 0 else { return 1 }
      let step = HomeReplayTrace.frameStep
      return Int(clamping: gap / step + (gap % step == 0 ? 0 : 1))
    }
  }
#endif
