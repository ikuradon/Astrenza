import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The real-data mode of the local gate (decision 0002, M2b-6b part 2). The app replays a trace the UI test runner
/// recorded from the world loop, through a verified in-memory store, `HomeFeed` and the home source. Per seed, the
/// replay must feed the home timeline exactly what the in-process workload feeds it: the same first page, then frame
/// by frame the same materialized updates (top, late, appended, removed, resolved), and in the end the same order of
/// posts. The reader's exercises are left out of both, because they depend on what the screen shows.
@MainActor
struct HomeReplayTests {
  nonisolated static let seeds = Array(UInt64(1)...20)

  /// What the in-process workload fed the materializer: the first page's rows and each frame's update.
  struct Fed: Equatable {
    var first: [HomeRow] = []
    var frames: [Int64] = []
    var updates: [HomeUpdate] = []
  }

  /// The world loop fed the way `HomeWorkloadSimulation` feeds it, without the reader.
  static func inProcess(seed: UInt64, duration: Int64) throws -> (fed: Fed, materializer: HomeMaterializer) {
    var world = HomeWorld(plan: HomeWorldPlan(seed: seed))
    var materializer = HomeMaterializer(authors: Set(HomeWorld.follows))
    var fed = Fed()
    let first = try HomeStoreReads.firstPage(world.store, authors: HomeWorld.follows)
    fed.first = materializer.start(first.events, context: first.context, cut: first.cut)
    world.start()
    var time: Int64 = 0
    while time < duration {
      time += HomeWorkloadSimulation.worldStep
      let events = world.advance(to: time)
      guard !events.isEmpty else { continue }
      let context = try HomeStoreReads.context(for: events, in: world.store) { materializer.profile($0) != nil }
      fed.frames.append(time)
      fed.updates.append(materializer.ingest(events, context: context))
    }
    #expect(world.violations.isEmpty, "seed \(seed): \(world.violations.prefix(3))")
    return (fed, materializer)
  }

  /// Writes `trace` where the replay reads the seed's trace, and opens it as the replay does.
  static func open(
    _ trace: HomeReplayTrace, seed: UInt64, byteBudget: Int = HomeReplayFeed.maximumTraceBytes
  ) throws -> HomeReplayFeed.Opened {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("home-replay-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try JSONEncoder().encode(trace).write(to: directory.appendingPathComponent(HomeReplayTrace.fileName(seed: seed)))
    return HomeReplayFeed.open(seed: seed, directory: directory.path, byteBudget: byteBudget)
  }

  @Test(.checksTheTestTools, arguments: seeds)
  func theReplayFeedsWhatTheInProcessWorkloadFeeds(_ seed: UInt64) async throws {
    // The trace as the UI test runner writes it, through its file encoding, opened as the replay opens it.
    let recorded = HomeReplayTrace.record(seed: seed)
    let trace = try JSONDecoder().decode(HomeReplayTrace.self, from: JSONEncoder().encode(recorded)).decoded()
    #expect(HomeReplayTrace.frameStep == HomeWorkloadSimulation.worldStep)
    let expected = try Self.inProcess(seed: seed, duration: trace.duration)

    guard case .feed(let feed) = try Self.open(recorded, seed: seed) else {
      Issue.record("seed \(seed): the trace did not open")
      return
    }
    var materializer = HomeMaterializer(authors: Set(feed.authors))
    let source = HomeTimelineSource(authors: Set(feed.authors), diagnosticsName: "replay-\(seed)")
    var fed = Fed()
    let page = try await feed.firstPage()
    fed.first = materializer.start(page.events, context: page.context, cut: page.cut)
    source.start(page.events, context: page.context, cut: page.cut)
    for batch in try await feed.batches(through: trace.duration) {
      fed.frames.append(batch.at)
      fed.updates.append(materializer.ingest(batch.events, context: batch.context))
      source.receive(batch.events, context: batch.context)
    }
    #expect(await feed.replayed == feed.batchCount)

    #expect(fed.first == expected.fed.first, "seed \(seed): first page")
    #expect(fed.frames == expected.fed.frames, "seed \(seed): batch times")
    let differing = Array(zip(fed.updates, expected.fed.updates)).firstIndex { $0.0 != $0.1 }
    #expect(
      fed.updates.count == expected.fed.updates.count && differing == nil, "seed \(seed): frame \(differing ?? -1)")
    #expect(materializer.order == expected.materializer.order, "seed \(seed): order")
    #expect(source.materializer.order == expected.materializer.order, "seed \(seed): the source's order")
    let ids = trace.initial.map(\.id) + trace.frames.flatMap { $0.events.map(\.id) }
    #expect(ids.filter(materializer.isRemoved) == ids.filter(expected.materializer.isRemoved), "seed \(seed): removed")

    // What the gate's real-data mode exercises on screen comes from the trace: every seed brings top inserts, late
    // inserts, removals and resolves.
    let top = fed.updates.reduce(0) { $0 + $1.top.count }
    let late = fed.updates.reduce(0) { $0 + $1.late.count }
    let removed = fed.updates.reduce(0) { $0 + $1.removed.count }
    let resolved = fed.updates.reduce(0) { $0 + $1.resolved.count }
    let appended = fed.updates.reduce(0) { $0 + $1.appended.count }
    print(
      "home replay seed \(seed): batches \(fed.updates.count) top \(top) late \(late) removed \(removed) "
        + "resolved \(resolved) appended \(appended)")
    #expect(top > 0 && late > 0 && removed > 0 && resolved > 0, "seed \(seed)")
  }

  /// A trace whose times are out of bounds is the seed's set-up problem, never a trap: a frame and the duration at the
  /// largest time, a negative time or duration, frames out of order, a frame after the duration, a duration over the
  /// bound. The events are the seed's own, so only the times are wrong.
  @Test func aTraceWithTimesOutOfBoundsIsAProblem() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    try #require(recorded.frames.count >= 2)
    let first = recorded.frames[0].events
    let second = recorded.frames[1].events
    let start = recorded.frames[0].at
    let end = recorded.duration
    let bound: Int64 = HomeReplayTrace.maximumDuration
    // Each case: the times of the frames (the first frame's events, then the second's) and the duration.
    let cases: [(times: [Int64], duration: Int64)] = [
      ([start, Int64.max], Int64.max),
      ([start, Int64.max], end),
      ([-50], end),
      ([start], -1),
      ([start + 50, start], end),
      ([start, end + 50], end),
      ([start], bound + 1),
    ]
    for (times, duration) in cases {
      let frames = zip(times, [first, second]).map { (at: $0.0, events: $0.1) }
      let trace = HomeReplayTrace(
        seed: 1, authors: recorded.authors, initial: recorded.initial, frames: frames, duration: duration)
      guard case .problem(let problem) = try Self.open(trace, seed: 1) else {
        Issue.record("a trace with frames at \(times) through \(duration) opened")
        continue
      }
      #expect(problem.hasPrefix("the trace for seed 1 could not be read: "), "\(problem)")
    }
  }

  /// A trace with a valid first page and an event in a scheduled batch altered after signing is the seed's set-up
  /// problem: `open` verifies every batch before it returns a feed, so no phase runs on it.
  @Test func aTraceWithAnUnverifiedScheduledBatchIsAProblem() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    try #require(recorded.frames.count >= 3)
    let index = recorded.frames.count / 2
    let event = try #require(recorded.frames[index].events.last)
    let altered = Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags,
      content: event.content + " (altered)", sig: event.sig)
    var frames = recorded.frames
    frames[index].events[frames[index].events.count - 1] = altered
    // The first page alone is valid: the store takes it.
    try HomeReplayStore().preload(recorded.initial)
    let trace = HomeReplayTrace(
      seed: 1, authors: recorded.authors, initial: recorded.initial, frames: frames, duration: recorded.duration)
    guard case .problem(let problem) = try Self.open(trace, seed: 1) else {
      Issue.record("a trace with an unverified event in batch \(index) opened")
      return
    }
    let failure = HomeReplayStore.Failure.unverified(event.id.hex)
    #expect(problem == "the trace for seed 1 could not be read: \(failure)", "\(problem)")
  }

  /// A trace with an event playback would not insert is the seed's set-up problem, not a failure at playback: a gap
  /// load holding an event of the first page or of a scheduled batch (inside its gap, so every other check accepts
  /// it), and a batch holding an event of an earlier batch. `open` inserts the whole trace once, in playback's order.
  @Test func aTraceWithAnEventStoredTwiceIsAProblem() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    try #require(recorded.fills.count == 3 && recorded.frames.count >= 3)
    let scheduled = recorded.frames.flatMap(\.events)
    struct Case {
      let name: String
      var frames: [(at: Int64, events: [Event])]
      var fills: [HomeReplayTrace.Fill]
    }
    var cases: [Case] = []
    for (index, fill) in recorded.fills.enumerated() {
      let stored = [
        ("the first page", recorded.initial.first { fill.range.contains($0.createdAt) }),
        ("a batch", scheduled.first { fill.range.contains($0.createdAt) }),
      ]
      for case (let source, let event?) in stored {
        var fills = recorded.fills
        fills[index] = HomeReplayTrace.Fill(
          gaps: fill.gaps, range: fill.range, batches: fill.batches + [[event]], failure: fill.failure,
          gapsAfter: fill.gapsAfter)
        cases.append(
          Case(name: "gap load \(index) holding an event of \(source)", frames: recorded.frames, fills: fills))
      }
    }
    try #require(cases.contains { $0.name.hasSuffix("a batch") }, "no gap load holds the time of a scheduled event")
    var frames = recorded.frames
    let last = frames.count - 1
    frames[last].events.append(try #require(recorded.frames[1].events.first))
    cases.append(Case(name: "the last batch holding an event of batch 1", frames: frames, fills: recorded.fills))
    for item in cases {
      let trace = HomeReplayTrace(
        seed: 1, authors: recorded.authors, initial: recorded.initial, frames: item.frames,
        duration: recorded.duration, gapFrames: recorded.gapFrames, fills: item.fills)
      guard case .problem(let problem) = try Self.open(trace, seed: 1) else {
        Issue.record("\(item.name): the trace opened")
        continue
      }
      #expect(problem.contains("notInsertable"), "\(item.name): \(problem)")
    }
    // The recorded trace itself opens.
    let trace = HomeReplayTrace(
      seed: 1, authors: recorded.authors, initial: recorded.initial, frames: recorded.frames,
      duration: recorded.duration, gapFrames: recorded.gapFrames, fills: recorded.fills)
    guard case .feed = try Self.open(trace, seed: 1) else {
      Issue.record("the recorded trace did not open")
      return
    }
  }

  /// A trace file larger than the byte budget is the seed's set-up problem, found before the file is decoded: the same
  /// file opens with a budget of its size and fails with one byte less. The recorded traces are far below the budget.
  @Test func aTraceFileOverTheByteBudgetIsAProblem() throws {
    let recorded = HomeReplayTrace.record(seed: 1)
    let size = try JSONEncoder().encode(recorded).count
    #expect(size * 8 < HomeReplayFeed.maximumTraceBytes, "seed 1's trace is \(size) bytes")
    guard case .feed = try Self.open(recorded, seed: 1, byteBudget: size) else {
      Issue.record("the trace did not open with a budget of its size")
      return
    }
    guard case .problem(let problem) = try Self.open(recorded, seed: 1, byteBudget: size - 1) else {
      Issue.record("the trace opened with a budget below its size")
      return
    }
    #expect(problem == "the trace for seed 1 is larger than \(size - 1) bytes")
  }

  /// The replay's clock saturates, so no time it is given traps it; within a trace's bounds it is the plain
  /// arithmetic it replaced.
  @Test func theReplayClockSaturates() {
    #expect(HomeReplayClock.advance(30_000, by: .max, upTo: .max) == .max)
    #expect(HomeReplayClock.advance(.max - 10, by: 1, upTo: .max) == .max)
    #expect(HomeReplayClock.advance(30_000, by: 0, upTo: 63_000) == 30_000)
    #expect(HomeReplayClock.steps(from: 30_000, to: .max) > 1_000_000)
    #expect(HomeReplayClock.steps(from: .min, to: .max) == .max)
    #expect(HomeReplayClock.steps(from: .max, to: .min) == 1)
    let step = HomeReplayTrace.frameStep
    for time in stride(from: Int64(0), through: 63_000, by: 1_250) {
      for next in stride(from: time - 100, through: time + 400, by: 7) {
        #expect(HomeReplayClock.steps(from: time, to: next) == Int(max(1, (next - time + step - 1) / step)))
      }
      for steps in 0...20 {
        #expect(HomeReplayClock.advance(time, by: steps, upTo: 63_000) == min(time + Int64(steps) * step, 63_000))
      }
    }
  }

  /// A trace whose event was altered after signing is refused: the replay store verifies every event.
  @Test func anAlteredEventIsRefused() throws {
    let trace = HomeReplayTrace.record(seed: 1)
    guard let frame = trace.frames.first, let text = frame.events.first, let event = try? Event(json: text) else {
      Issue.record("no batch")
      return
    }
    let altered = Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt + 1, kind: event.kind, tags: event.tags,
      content: event.content, sig: event.sig)
    let store = HomeReplayStore()
    #expect(throws: HomeReplayStore.Failure.unverified(event.id.hex)) { try store.add([altered]) }
    try store.add([event])
    #expect(throws: HomeReplayStore.Failure.notInserted(event.id.hex)) { try store.add([event]) }
  }
}
