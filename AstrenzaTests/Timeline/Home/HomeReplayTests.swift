import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza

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

  @Test(arguments: seeds)
  func theReplayFeedsWhatTheInProcessWorkloadFeeds(_ seed: UInt64) async throws {
    // The trace as the UI test runner writes it, through its file encoding.
    let written = try JSONEncoder().encode(HomeReplayTrace.record(seed: seed))
    let trace = try JSONDecoder().decode(HomeReplayTrace.self, from: written).decoded()
    #expect(HomeReplayTrace.frameStep == HomeWorkloadSimulation.worldStep)
    let expected = try Self.inProcess(seed: seed, duration: trace.duration)

    let feed = try HomeReplayFeed(trace)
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
