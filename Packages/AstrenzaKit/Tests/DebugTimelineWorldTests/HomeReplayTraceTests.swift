import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing

/// The replay trace of the real-data mode of the local gate (decision 0002, M2b-6b part 2): the UI test runner records
/// the world loop's store, and the app replays it.
struct HomeReplayTraceTests {
  /// The recorder is deterministic: a seed gives the same trace every time.
  @Test(arguments: [UInt64(1), 7, 20])
  func aSeedRecordsTheSameTrace(_ seed: UInt64) {
    #expect(HomeReplayTrace.record(seed: seed) == HomeReplayTrace.record(seed: seed))
  }

  /// The trace holds the store's contents before the sync and its batches after: initial events, batches in time order
  /// on the frame step, and the plan's time and the settle time covered.
  @Test func aTraceHoldsTheStoreBeforeAndItsBatchesAfter() throws {
    let trace = HomeReplayTrace.record(seed: 3)
    let plan = HomeWorldPlan(seed: 3)
    #expect(trace.seed == 3)
    #expect(trace.duration == HomeWorldPlan.duration + HomeReplayTrace.settle)
    #expect(trace.authors == HomeWorld.follows.map(\.hex))
    let decoded = try trace.decoded()
    #expect(decoded.initial.map(\.id) == plan.preloaded.map(\.id))
    #expect(!decoded.frames.isEmpty)
    #expect(decoded.frames.allSatisfy { $0.at % HomeReplayTrace.frameStep == 0 && !$0.events.isEmpty })
    #expect(decoded.frames.map(\.at) == decoded.frames.map(\.at).sorted())
    #expect(decoded.frames.last.map { $0.at <= trace.duration } == true)
  }

  /// The trace survives its file: encoded and decoded, the same events, each one byte for byte as signed.
  @Test func aTraceRoundTripsThroughJSON() throws {
    let trace = HomeReplayTrace.record(seed: 5)
    let read = try JSONDecoder().decode(HomeReplayTrace.self, from: JSONEncoder().encode(trace))
    #expect(read == trace)
    let events = try read.decoded().frames.flatMap(\.events)
    var world = HomeWorld(plan: HomeWorldPlan(seed: 5))
    world.start()
    var stored: [Event] = []
    var time: Int64 = 0
    while time < trace.duration {
      time += HomeReplayTrace.frameStep
      stored += world.advance(to: time)
    }
    #expect(events.map(\.rawJSON) == stored.map(\.rawJSON))
  }

  /// A trace whose event does not parse is refused.
  @Test func aBrokenEventIsRefused() {
    let trace = HomeReplayTrace(seed: 1, authors: [], initial: [], frames: [], duration: 0)
    var data = try? JSONEncoder().encode(trace)
    if let text = data.flatMap({ String(validating: $0, as: UTF8.self) }) {
      data = Data(text.replacingOccurrences(of: "\"initial\":[]", with: "\"initial\":[\"{}\"]").utf8)
    }
    let broken = data.flatMap { try? JSONDecoder().decode(HomeReplayTrace.self, from: $0) }
    #expect(broken?.initial == ["{}"])
    #expect(throws: HomeReplayTrace.DecodingError.self) { try broken?.decoded() }
  }
}
