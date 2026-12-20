import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import RelayCore
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// Gap loads in the real-data mode of the local gate (decision 0002, UX-3). The trace records the sync's gaps whenever
/// they changed and, after the plan, the gap loads the workload's exercises run (relay B's gap in the middle, then the
/// bottom gap with relay A dropping under the load, then again); the replay delivers a load's batches only when that
/// gap row is tapped, through `HomeFeed` and the source as the app's sync batches. Per seed, it must feed the home
/// timeline exactly what the in-process workload feeds it, and every gap row must sit below the posts of its range.
@MainActor
struct HomeReplayGapTests {
  /// What a run fed the home timeline: the sync's gaps when they changed, every gap load, the order it ended with, and
  /// (the replay) the gap rows misplaced after a load.
  struct Fed {
    var gapFrames: [Int64] = []
    var gaps: [[ClosedRange<Int64>]] = []
    var loads: [GapLoad] = []
    var order: [HomeOrder] = []
    var misplaced: [String] = []
  }

  /// A gap load: its range, the updates of the batches it stored, its failure and the gaps after it.
  struct GapLoad: Equatable {
    var range: ClosedRange<Int64>
    var updates: [HomeUpdate]
    var failure: HomeGapFailure?
    var gapsAfter: [ClosedRange<Int64>]
  }

  /// The world loop fed the way `HomeWorkloadSimulation` feeds it, without the reader.
  @MainActor
  struct InProcess {
    var world: HomeWorld
    var materializer = HomeMaterializer(authors: Set(HomeWorld.follows))
    var time: Int64 = 0
    var fed = Fed()

    init(seed: UInt64) throws {
      world = HomeWorld(plan: HomeWorldPlan(seed: seed))
      let first = try HomeStoreReads.firstPage(world.store, authors: HomeWorld.follows)
      _ = materializer.start(first.events, context: first.context, cut: first.cut)
      world.start()
    }

    /// One frame: what the store inserted, ingested.
    mutating func advance() throws -> HomeUpdate? {
      time += HomeWorkloadSimulation.worldStep
      let events = world.advance(to: time)
      guard !events.isEmpty else { return nil }
      let materializer = materializer
      let context = try HomeStoreReads.context(for: events, in: world.store) { materializer.profile($0) != nil }
      return self.materializer.ingest(events, context: context)
    }

    /// A tap on the gap row of `range`; `dropping`: relay A drops its connection in the frame of the tap and is
    /// reachable again ten frames later.
    mutating func load(_ range: ClosedRange<Int64>, dropping: Bool) throws {
      let relayA = HomeWorldPlan.relays[0]
      let stops = world.gapStops.count
      world.fillGap(range)
      if dropping { world.outage(relayA) }
      var updates: [HomeUpdate] = []
      var frames = 0
      repeat {
        frames += 1
        if let update = try advance() { updates.append(update) }
        if dropping, frames == 10 { world.reachable(relayA) }
      } while world.isFillingGap || (dropping && frames <= 10)
      let failure = world.gapStops.stops(since: stops).first { $0 != .stalled(.pageBudget) }
      fed.loads.append(
        GapLoad(range: range, updates: updates, failure: failure.map(HomeGapReason.failure), gapsAfter: world.gaps))
    }
  }

  /// The in-process run and its gap exercises: a tap on the middle gap's row, on the bottom gap's while relay A drops
  /// its connection, and once relay A is open again, on the bottom gap's again.
  static func inProcess(seed: UInt64, duration: Int64) throws -> Fed {
    var run = try InProcess(seed: seed)
    while run.time < duration {
      _ = try run.advance()
      if run.world.gaps != (run.fed.gaps.last ?? []) {
        run.fed.gapFrames.append(run.time)
        run.fed.gaps.append(run.world.gaps)
      }
    }
    try run.load(try #require(run.world.gaps.last { $0.lowerBound > World.epoch }), dropping: false)
    let bottom = try #require(run.world.gaps.first { $0.lowerBound < World.epoch })
    try run.load(bottom, dropping: true)
    var waited = 0
    while run.world.link(HomeWorldPlan.relays[0]) != .open || waited < 120 {
      waited += 1
      #expect(try run.advance() == nil, "seed \(seed): the store inserted events between the gap loads")
    }
    try run.load(try #require(run.world.gaps.first { $0.lowerBound == bottom.lowerBound }), dropping: false)
    #expect(run.world.violations.isEmpty, "seed \(seed): \(run.world.violations.prefix(3))")
    run.fed.order = run.materializer.order
    return run.fed
  }

  /// Every gap row sits below the posts of its range and above older posts.
  static func misplacedGapRows(_ source: HomeTimelineSource) -> [String] {
    let ids = source.rowIDs
    return ids.enumerated().compactMap { index, id in
      guard let lower = HomeGap.lowerBound(of: id) else { return nil }
      let above = ids[..<index].compactMap { source.post($0) }.last
      let below = ids[(index + 1)...].compactMap { source.post($0) }.first
      if let above, above.createdAt < lower { return "\(id.rawValue) below a post at \(above.createdAt)" }
      if let below, below.createdAt >= lower { return "\(id.rawValue) above a post at \(below.createdAt)" }
      return nil
    }
  }

  /// The replay of the seed's trace: the first page and every batch, then each recorded gap load as a tap on its row
  /// delivers it. Returns what the replay fed and the misplaced gap rows after each load.
  static func replay(
    seed: UInt64, mutant: HomeTimelineMutant? = nil
  ) async throws -> Fed {
    let recorded = HomeReplayTrace.record(seed: seed)
    guard case .feed(let feed) = try HomeReplayTests.open(recorded, seed: seed) else {
      Issue.record("seed \(seed): the trace did not open")
      return Fed()
    }
    var materializer = HomeMaterializer(authors: Set(feed.authors))
    let source = HomeTimelineSource(authors: Set(feed.authors), diagnosticsName: "replay-\(seed)", mutant: mutant)
    var taps: [ClosedRange<Int64>] = []
    source.gapLoadRequested = { _, range, _ in taps.append(range) }
    var fed = Fed()
    var now = 1.0
    let tick = {
      now += 1.0 / 60
      source.tick(now: now)
    }
    let page = try await feed.firstPage()
    _ = materializer.start(page.events, context: page.context, cut: page.cut)
    source.start(page.events, context: page.context, cut: page.cut)
    for batch in try await feed.batches(through: feed.duration) {
      _ = materializer.ingest(batch.events, context: batch.context)
      source.receive(batch.events, context: batch.context)
    }
    tick()
    fed.gapFrames = feed.gapFrames.map(\.at)
    fed.gaps = feed.gapFrames.map(\.gaps)
    for recordedFill in feed.fills {
      // The sync reports the gaps; the row of the load is tapped; the load is delivered only then.
      source.showGaps(recordedFill.gaps)
      tick()
      let id = HomeGap.rowID(lowerBound: recordedFill.range.lowerBound)
      // A tap asking for another range gets no load and uses none up: another lower bound, or the same lower bound
      // with another upper bound (a narrower or wider gap shown in the same row).
      let (low, high) = (recordedFill.range.lowerBound, recordedFill.range.upperBound)
      for other in [(low + 1)...max(low + 1, high), low...(high + 1), low...max(low, high - 1)]
      where other != recordedFill.range {
        #expect(try await feed.fill(range: other).fill == nil, "seed \(seed): a load for \(other)")
      }
      source.loadGap(id)
      #expect(taps.last == recordedFill.range, "seed \(seed): the tap on \(id.rawValue) asked \(taps)")
      let asked = try #require(taps.last)
      let fill = try #require(try await feed.fill(range: asked).fill)
      let updates = fill.batches.map { materializer.ingest($0.events, context: $0.context) }
      source.receiveReplayed(fill, for: id)
      tick()
      tick()
      fed.loads.append(
        GapLoad(range: fill.range, updates: updates, failure: fill.failure, gapsAfter: fill.gapsAfter))
      fed.misplaced += misplacedGapRows(source)
    }
    #expect(await feed.delivered == feed.fills.count)
    #expect(source.materializer.order == materializer.order, "seed \(seed): the source's order")
    fed.order = materializer.order
    return fed
  }

  @Test(arguments: HomeReplayTests.seeds)
  func theReplaysGapLoadsFeedWhatTheWorkloadsFeed(_ seed: UInt64) async throws {
    let expected = try Self.inProcess(seed: seed, duration: HomeWorldPlan.duration + HomeReplayTrace.settle)
    let replayed = try await Self.replay(seed: seed)
    #expect(replayed.gapFrames == expected.gapFrames, "seed \(seed): gap frames")
    #expect(replayed.gaps == expected.gaps, "seed \(seed): gaps")
    #expect(replayed.loads == expected.loads, "seed \(seed): gap loads")
    #expect(replayed.order == expected.order, "seed \(seed): order")
    #expect(replayed.misplaced.isEmpty, "seed \(seed): \(replayed.misplaced.prefix(3))")
    // What the gate's gap phases exercise comes from the trace: the middle load brings posts, the bottom gap's load
    // relay A's drop stalls fails, and the load after it ends.
    let fills = replayed.loads
    try #require(fills.count == 3, "seed \(seed): \(fills.count) gap loads")
    #expect(fills[0].updates.reduce(0) { $0 + $1.late.count + $1.top.count } > 0, "seed \(seed): the middle load")
    #expect(fills[1].failure == .unreachable, "seed \(seed): the stalled load")
    #expect(fills[2].failure == nil, "seed \(seed): the load after it")
  }

  /// The `fillBelowGap` mutant delivers a load's posts below its gap row: the replay's placement check fails it.
  @Test func aLoadDeliveredBelowTheGapRowFailsTheReplay() async throws {
    let replayed = try await Self.replay(seed: 1, mutant: .fillBelowGap)
    #expect(!replayed.misplaced.isEmpty)
  }

  /// The failure a gap row shows is the same whether the app maps the sync's stop or the recorder did.
  @Test func theRecorderMapsStopsAsTheAppDoes() {
    let stops: [RangeStop] = [
      .paused(.networkPathDown), .paused(.background), .stalled(.unreachable), .stalled(.silent), .stalled(.auth),
      .stalled(.refused("blocked")), .stalled(.saturatedSecond(1)), .stalled(.relayHasMore), .stalled(.pageBudget),
      .stalled(.limitsChanged), .cannotServe, .replanned, .timeLimit,
    ]
    for stop in stops { #expect(HomeGapReason.failure(stop) == HomeReplayTrace.failure(stop), "\(stop)") }
    #expect(Set(stops.map(HomeGapReason.failure)) == Set(HomeGapFailure.allCases))
  }

  /// Gaps out of bounds are the seed's set-up problem, never a trap: gap frames out of order or after the duration,
  /// gaps out of order, overlapping or reversed, a load whose row is not among the gaps, a load's event outside its gap
  /// or altered after signing, too many loads.
  @Test func aTraceWithGapsOutOfBoundsIsAProblem() throws {
    let recorded = try HomeReplayTrace.record(seed: 1).decoded()
    try #require(recorded.fills.count == 3 && !recorded.gapFrames.isEmpty)
    let middle = recorded.fills[0]
    let event = try #require(middle.batches.first?.first)
    let altered = Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags,
      content: event.content + " (altered)", sig: event.sig)
    let outside = try #require(recorded.frames.last?.events.first { !middle.range.contains($0.createdAt) })
    let fill = { (gaps: [ClosedRange<Int64>], range: ClosedRange<Int64>, batches: [[Event]]) in
      HomeReplayTrace.Fill(gaps: gaps, range: range, batches: batches, failure: nil, gapsAfter: [])
    }
    let (low, high) = (middle.range.lowerBound, middle.range.upperBound)
    let cases: [(gapFrames: [(at: Int64, gaps: [ClosedRange<Int64>])], fills: [HomeReplayTrace.Fill])] = [
      ([(100, [low...high]), (50, [low...high])], []),
      ([(recorded.duration + 50, [low...high])], []),
      ([(100, [low...high, (low - 10)...(low - 5)])], []),
      ([(100, [(low - 10)...(low + 1), low...high])], []),
      ([(100, [-5...high])], []),
      ([], [fill([low...high], (low + 1)...high, middle.batches)]),
      ([], [fill([low...high], low...high, middle.batches + [[outside]])]),
      ([], [fill([low...high], low...high, [[altered]])]),
      ([], Array(repeating: fill([low...high], low...high, []), count: HomeReplayTrace.maximumFills + 1)),
    ]
    for (index, (gapFrames, fills)) in cases.enumerated() {
      let trace = HomeReplayTrace(
        seed: 1, authors: recorded.authors, initial: recorded.initial, frames: recorded.frames,
        duration: recorded.duration, gapFrames: gapFrames, fills: fills)
      guard case .problem(let problem) = try HomeReplayTests.open(trace, seed: 1) else {
        Issue.record("case \(index) opened")
        continue
      }
      #expect(problem.hasPrefix("the trace for seed 1 could not be read: "), "case \(index): \(problem)")
    }
  }
}
