import TimelineSources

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
  /// keychain and writes no defaults. Batch reads and gap loads run in turn, in the order they were asked for: a tap
  /// that arrives while a batch read waits for its context waits for it.
  actor HomeReplayFeed {
    /// What a tap's request for a recorded gap load got.
    enum FillOutcome: Sendable {
      case delivered(HomeReplayFill)
      /// No load is delivered for the tap, and why (the replay records it as a problem; the row's load ends).
      case refused(String)

      var fill: HomeReplayFill? {
        if case .delivered(let fill) = self { fill } else { nil }
      }
    }

    nonisolated let authors: [PublicKey]
    nonisolated let duration: Int64
    /// Batches in the trace.
    nonisolated let batchCount: Int
    /// The sync's gaps at each frame where they changed, and the gap loads recorded after the plan (UX-3).
    nonisolated let gapFrames: [(at: Int64, gaps: [ClosedRange<Int64>])]
    nonisolated let fills: [HomeReplayTrace.Fill]
    /// The ids of the notes only a lookup stores (`HomeReplayTrace.lookedUp`).
    nonisolated let lookedUpIDs: Set<EventID>
    private let frames: [(at: Int64, events: [Event])]
    /// The notes only a lookup stores, by id, and those stored so far.
    private let lookedUp: [EventID: Event]
    private var lookedUpStored: Set<EventID> = []
    /// The spare top inserts of repeated fling attempts (`HomeReplayTrace.coastInserts`), and those stored so far.
    private let coastInserts: [Event]
    private(set) var coastInsertsStored = 0
    /// The notes the relaunch stores before it reads its window (`HomeReplayTrace.relaunchInserts`), and whether it did.
    private let relaunchInserts: [Event]
    private(set) var relaunchInsertsStored = false
    private let store: HomeReplayStore
    private let feed: HomeFeed
    private var next = 0
    /// Gap loads delivered so far.
    private(set) var delivered = 0
    /// Batch reads and gap loads asked for and not ended yet (one runs, the others wait their turn).
    private(set) var calls = 0
    private var lastCall: Task<Void, Never>?
    /// Awaited before each context read (unit tests hold a read there, as a slow read would wait).
    private let beforeContextRead: (@Sendable () async -> Void)?

    /// The outcome of opening a seed's trace file.
    enum Opened {
      case feed(HomeReplayFeed)
      /// Why the trace cannot be replayed (the replay reports it as the seed's set-up failure).
      case problem(String)
    }

    /// Reads the seed's trace from `directory` and opens its feed. A file larger than `byteBudget` (checked before it is
    /// decoded), a file that cannot be read or decoded, a trace of
    /// another seed, times or gaps out of bounds (`HomeReplayTrace.checkTimes()`, `checkGaps()`), a gap load's event
    /// outside its gap, looked-up notes out of bounds (`decodedLookedUp(besides:)`: too many, not a kind 1 note, held
    /// twice), and an event that does not parse or verify are each a problem, never a trap. Every event is verified
    /// here, the scheduled batches', the gap loads' and the looked-up notes' included, and the whole trace is inserted
    /// once in the order playback stores it, so an unverified trace, or one with an event playback would not insert,
    /// fails at set-up, before any phase runs. So do spare top inserts out of bounds (`checkedCoastInserts`), and they
    /// are verified and inserted after the gap loads, as playback may store them after any batch; and the relaunch's
    /// notes out of bounds (`checkedRelaunchInserts`), verified and inserted last, as the relaunch stores them.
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

    init(
      _ trace: HomeReplayTrace.Decoded, beforeContextRead: (@Sendable () async -> Void)? = nil
    ) throws(HomeReplayStore.Failure) {
      self.beforeContextRead = beforeContextRead
      authors = trace.authors
      duration = trace.duration
      frames = trace.frames
      batchCount = trace.frames.count
      gapFrames = trace.gapFrames
      fills = trace.fills
      let notes = try HomeReplayStore.verified(trace.lookedUp).map(\.event)
      lookedUp = Dictionary(notes.map { ($0.id, $0) }) { first, _ in first }
      lookedUpIDs = Set(lookedUp.keys)
      coastInserts = try HomeReplayStore.verified(trace.coastInserts).map(\.event)
      relaunchInserts = try HomeReplayStore.verified(trace.relaunchInserts).map(\.event)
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
      try Self.insert(coastInserts, into: &scratch, batch: "the spare top inserts")
      try Self.insert(relaunchInserts, into: &scratch, batch: "the relaunch's notes")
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

    /// The window of a relaunch that restores `saved`, as the app's launch reads it (`HomeFeed`, the position from a
    /// position store): the in-process relaunch of the replay's restore phase. The relaunch's notes are stored first,
    /// once, so more posts are above the saved one than the window reads.
    func restoringWindow(_ saved: HomeSavedPosition) async throws -> (window: HomeStoreWindow, restore: HomeRestore?) {
      try await inTurn { try await self.readRelaunchWindow(saved) }
    }

    private func readRelaunchWindow(
      _ saved: HomeSavedPosition
    ) async throws -> (window: HomeStoreWindow, restore: HomeRestore?) {
      if !relaunchInsertsStored {
        relaunchInsertsStored = true
        try store.add(relaunchInserts)
      }
      let first = try await HomeFeed(store: store, authors: authors, positions: MemoryHomePosition(saved))
        .restoringWindow()
      return (first.window, first.restore)
    }

    /// A tap on the scan row: its page and the span's counts, as the app's feed reads them (`HomeFeed.scan`).
    func scan(_ request: HomeScanRequest) async throws -> HomeScanRead {
      try await inTurn { try await self.feed.scan(request) }
    }

    /// The span's counts read again (`HomeFeed.spanCounts`).
    func spanCounts(_ request: HomeSpanCountRequest) async throws -> HomeSpanCounts {
      try await inTurn { try await self.feed.spanCounts(request) }
    }

    /// The next recorded load, for a tap on a gap row that asked for `range`: its batches stored and read with their
    /// context, as the sync's fill stores them. Refused (never a trap) while batches of the trace are still to replay
    /// (the trace recorded its loads after every batch), when every load was delivered, or when the next load is not of
    /// exactly that range (a row keeps its lower bound when its range narrows, so both bounds must match). Only a tap on
    /// that row asks.
    func fill(range: ClosedRange<Int64>) async throws -> FillOutcome {
      try await inTurn { try await self.deliverFill(range: range) }
    }

    /// The source's lookup of `ids` (`HomeReplayPreviews`): the notes of them only a lookup stores and not stored yet,
    /// stored now and read with their context, as the app's lookup stores what it found; `nil` when none is.
    func lookUp(_ ids: [EventID]) async throws -> HomeReplayBatch? {
      try await inTurn { try await self.storeLookedUp(ids) }
    }

    private func storeLookedUp(_ ids: [EventID]) async throws -> HomeReplayBatch? {
      let notes = ids.compactMap { lookedUp[$0] }.filter { lookedUpStored.insert($0.id).inserted }
      guard !notes.isEmpty else { return nil }
      try store.add(notes)
      return HomeReplayBatch(at: -1, events: notes, context: try await context(for: notes))
    }

    /// The next spare top insert (`HomeReplayTrace.coastInserts`), stored now and read with its context, for a repeated
    /// attempt of the fling step to hold in its coast; `nil` when every spare was stored.
    func coastInsert() async throws -> HomeReplayBatch? {
      try await inTurn { try await self.storeCoastInsert() }
    }

    private func storeCoastInsert() async throws -> HomeReplayBatch? {
      guard coastInsertsStored < coastInserts.count else { return nil }
      let note = coastInserts[coastInsertsStored]
      coastInsertsStored += 1
      try store.add([note])
      return HomeReplayBatch(at: -1, events: [note], context: try await context(for: [note]))
    }

    /// The batches due by `milliseconds`, in order, each stored and read with its context.
    func batches(through milliseconds: Int64) async throws -> [HomeReplayBatch] {
      try await inTurn { try await self.readBatches(through: milliseconds) }
    }

    /// Runs `operation` once every call asked for before it has ended.
    private func inTurn<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
      calls += 1
      defer { calls -= 1 }
      let previous = lastCall
      let call = Task { () async throws -> T in
        await previous?.value
        return try await operation()
      }
      lastCall = Task { _ = try? await call.value }
      return try await call.value
    }

    private func deliverFill(range: ClosedRange<Int64>) async throws -> FillOutcome {
      guard next == frames.count else {
        return .refused("\(frames.count - next) batches of the trace are still to replay")
      }
      guard delivered < fills.count else { return .refused("every recorded gap load was delivered") }
      let fill = fills[delivered]
      guard fill.range == range else {
        return .refused("the next recorded gap load is of \(fill.range), not of \(range)")
      }
      delivered += 1
      var batches: [HomeReplayBatch] = []
      for events in fill.batches {
        try store.add(events)
        batches.append(HomeReplayBatch(at: -1, events: events, context: try await context(for: events)))
      }
      return .delivered(
        HomeReplayFill(range: fill.range, batches: batches, failure: fill.failure, gapsAfter: fill.gapsAfter))
    }

    private func readBatches(through milliseconds: Int64) async throws -> [HomeReplayBatch] {
      var batches: [HomeReplayBatch] = []
      while next < frames.count, frames[next].at <= milliseconds {
        let frame = frames[next]
        next += 1
        try store.add(frame.events)
        batches.append(
          HomeReplayBatch(at: frame.at, events: frame.events, context: try await context(for: frame.events)))
      }
      return batches
    }

    private func context(for events: [Event]) async throws -> [Event] {
      await beforeContextRead?()
      return try await feed.context(for: events)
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
