#if canImport(Darwin)
  import Darwin
  import Foundation
  import NostrKit
  import RelayCore
  import RelayPool
  import RelayPoolTestSupport
  import Synchronization
  import Testing

  @testable import Sync

  /// One reading of the burst: when, frames produced, consumed by the pool, events stored, and the footprint.
  struct BurstSample {
    let time: Double
    let produced: Int
    let consumed: Int
    let stored: Int
    let footprint: UInt64
  }

  /// What the burst measurement records, from the wire thread, the pool's consumer and the stored-events stream.
  final class BurstTimeline: Sendable {
    struct State {
      var produced = 0
      var consumed = 0
      var stored = 0
      var producedAt: [Double]
      var consumedAt: [Double]
      var storedAt: [EventID: Double] = [:]
      var samples: [BurstSample] = []
    }

    let state: Mutex<State>

    init(count: Int) {
      let zeros = [Double](repeating: 0, count: count)
      state = Mutex(State(producedAt: zeros, consumedAt: zeros))
    }

    var stored: Int { state.withLock { $0.stored } }

    func sample() {
      let at = BurstClock.now()
      let memory = BurstClock.footprint()
      state.withLock {
        $0.samples.append(
          BurstSample(time: at, produced: $0.produced, consumed: $0.consumed, stored: $0.stored, footprint: memory))
      }
    }
  }

  enum BurstClock {
    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    /// The process's physical footprint, as the system counts it against the app.
    static func footprint() -> UInt64 {
      var info = task_vm_info_data_t()
      var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
      let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
        }
      }
      return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    static func percentile(_ values: [Double], _ fraction: Double) -> String {
      let sorted = values.sorted()
      guard !sorted.isEmpty else { return "-" }
      return ms(sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))])
    }

    static func ms(_ seconds: Double) -> String { String(format: "%.1f ms", seconds * 1000) }
  }

  /// Measures the transport stream and the ingest buffer under a burst (decision 0002, M2b-6b part 2): 5,000 events in
  /// one second on one live subscription, through the sync shell (the pool, its ingest pipeline with signature checks,
  /// the GRDB store writer, the stored-events stream). The transport stream is the one `URLSessionWebSocketConnection`
  /// keeps: an unbounded `AsyncStream` filled at the wire's pace, its one consumer awaiting the pool for each frame.
  /// Opt-in (`ASTRENZA_MEASURE_BURST=1`, and `ASTRENZA_BURST_COUNT` for another count): it prints numbers and checks
  /// nothing but that every event was stored.
  @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ASTRENZA_MEASURE_BURST"] == "1"))
  struct SyncBurstMeasurement {
    typealias Fix = SyncFixtures

    static let count = ProcessInfo.processInfo.environment["ASTRENZA_BURST_COUNT"].flatMap(Int.init) ?? 5_000
    static let seconds = 1.0

    /// The burst's events, and the frames the relay sends for them on the live subscription.
    static func burst(_ bed: SyncTestBed) -> ([Event], [(socket: Int, frame: TransportEvent)]) {
      let events = (0..<count).map {
        Fix.authors[0].sign(
          createdAt: Fix.now + 1 + Int64($0), kind: 1, content: "burst note \($0) " + String(repeating: "x", count: 200)
        )
      }
      var frames: [(socket: Int, frame: TransportEvent)] = []
      for event in events {
        for case .event(let socket, let frame) in bed.network.publish(event, on: Fix.relayA) {
          frames.append((socket, frame))
        }
      }
      return (events, frames)
    }

    /// Records when each event of the burst is stored.
    static func recordStored(
      _ stream: AsyncStream<[Event]>, ids: Set<EventID>, into timeline: BurstTimeline
    ) -> Task<Void, Never> {
      Task {
        for await batch in stream {
          let at = BurstClock.now()
          let done = timeline.state.withLock { state in
            for event in batch where ids.contains(event.id) && state.storedAt[event.id] == nil {
              state.storedAt[event.id] = at
              state.stored += 1
            }
            return state.stored >= ids.count
          }
          if done { return }
        }
      }
    }

    /// The wire: frames at an even pace over `seconds`, from a thread of their own (URLSession's delegate queue).
    static func produce(
      _ frames: [TransportEvent], into continuation: AsyncStream<TransportEvent>.Continuation,
      timeline: BurstTimeline, start: Double
    ) {
      let producer = Thread {
        for (number, frame) in frames.enumerated() {
          let due = start + seconds * Double(number) / Double(frames.count)
          while BurstClock.now() < due { usleep(50) }
          timeline.state.withLock {
            $0.producedAt[number] = BurstClock.now()
            $0.produced += 1
          }
          continuation.yield(frame)
        }
      }
      producer.start()
    }

    @Test func aBurstOfFiveThousandEventsInOneSecond() async throws {
      let bed = try SyncWorld.make(notes: [0: Fix.notes(Fix.authors[0], count: 2)])
      await bed.discoverAndStart()
      let (events, frames) = Self.burst(bed)
      try #require(frames.count == Self.count, "the live subscription got \(frames.count) frames")
      let socket = bed.transport.connections[frames[0].socket]
      let timeline = BurstTimeline(count: Self.count)
      let storing = Self.recordStored(await bed.sync.storedEvents(), ids: Set(events.map(\.id)), into: timeline)
      // The transport stream as the URLSession connection keeps it.
      let (stream, continuation) = AsyncStream.makeStream(of: TransportEvent.self, bufferingPolicy: .unbounded)
      let consuming = Task {
        var number = 0
        for await frame in stream {
          await socket.deliver(frame)
          let at = BurstClock.now()
          timeline.state.withLock {
            $0.consumedAt[number] = at
            $0.consumed += 1
          }
          number += 1
        }
      }
      let baseline = BurstClock.footprint()
      let sampling = Mutex(true)
      let sampler = Thread {
        while sampling.withLock({ $0 }) {
          timeline.sample()
          usleep(5_000)
        }
      }
      sampler.start()
      let start = BurstClock.now()
      Self.produce(frames.map(\.frame), into: continuation, timeline: timeline, start: start)
      while timeline.stored < Self.count, BurstClock.now() < start + 120 {
        try await Task.sleep(for: .milliseconds(10))
      }
      let end = BurstClock.now()
      sampling.withLock { $0 = false }
      continuation.finish()
      await consuming.value
      storing.cancel()
      let state = timeline.state.withLock { $0 }
      #expect(state.stored == Self.count, "\(state.stored) of \(Self.count) events were stored")
      let bytes = frames.reduce(0) { total, item in
        guard case .message(let bytes) = item.frame else { return total }
        return total + bytes.count
      }
      Self.report(state, events: events, window: (start, end), baseline: baseline, frameBytes: bytes / Self.count)
    }

    static func report(
      _ state: BurstTimeline.State, events: [Event], window: (start: Double, end: Double), baseline: UInt64,
      frameBytes: Int
    ) {
      let (start, end) = window
      let lastFrame = state.producedAt.max() ?? start
      let transport = (0..<count).map { state.consumedAt[$0] - state.producedAt[$0] }
      let stored = events.indices.compactMap { number in
        state.storedAt[events[number].id].map { $0 - state.producedAt[number] }
      }
      let transportBacklog = state.samples.map { $0.produced - $0.consumed }.max() ?? 0
      let ingestBacklog = state.samples.map { $0.consumed - $0.stored }.max() ?? 0
      let peak = state.samples.map(\.footprint).max() ?? baseline
      print(
        """
        BURST \(count) events in \(seconds) s (\(frameBytes) bytes a frame), sent over \(BurstClock.ms(lastFrame - start))
        BURST transport stream: max backlog \(transportBacklog) frames (\(transportBacklog * frameBytes / 1024) KiB); \
        wait p50 \(BurstClock.percentile(transport, 0.5)) p95 \(BurstClock.percentile(transport, 0.95)) \
        max \(BurstClock.percentile(transport, 1))
        BURST ingest (pipeline, signature checks, store writer): max backlog \(ingestBacklog) events; frame to stored \
        p50 \(BurstClock.percentile(stored, 0.5)) p95 \(BurstClock.percentile(stored, 0.95)) \
        max \(BurstClock.percentile(stored, 1))
        BURST all stored \(BurstClock.ms(end - lastFrame)) after the last frame; \(Int(Double(count) / (end - start))) \
        events/s overall
        BURST footprint: baseline \(baseline / 1_048_576) MiB, peak \(peak / 1_048_576) MiB \
        (+\((Int64(peak) - Int64(baseline)) / 1_048_576) MiB)
        """)
    }
  }
#endif
