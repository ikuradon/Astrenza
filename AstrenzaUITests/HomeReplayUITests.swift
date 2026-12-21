import DebugTimelineWorld
import Foundation
import HomeTimeline
import XCTest

/// The real-data mode of the local gate (decision 0002, M2b-6b part 2): TL-1 on the home timeline with real-data
/// batches. This runner records each seed's world-loop workload (`HomeReplayTrace.record`: fake relays, the home sync
/// machine and an in-memory store in virtual time) and writes the traces. The app links none of that: in a debug
/// build on the simulator, launched with `-AstrenzaHomeReplay <dir>`, it replays them through a verified in-memory
/// store, `HomeFeed`, `HomeTimelineSource` and the collection list, and the anchor probe judges every phase. Green only
/// when every seed of `TIMELINE_SEEDS` (default `1-20`) ran its steps in order with every phase passed (none skipped
/// or inconclusive) and every real interaction delivered, replayed its whole trace, and applied top inserts, late
/// inserts, removals and resolves on screen, with a top insert held during the fling and released at its end, then
/// delivered the trace's gap loads on taps of their rows, restored the reading position after a relaunch with more posts
/// above it than the window reads, and loaded the relaunched list's scan row from both ends (its older end once under
/// the upper-half exception, once after an inset change ended the tap's token); and when
/// late changes waited on screen in the run. `scripts/spike-report.py --strict-home` checks the same report file
/// against its dumped evidence (`PROBE_REPORT_DIR`).
final class HomeReplayUITests: XCTestCase {
  static let expectedPhases = [
    "topInserts", "drag", "resolves", "fling", "resolves", "gapLoad", "gapLoad", "gapLoad", "relaunchRestore",
    "gapLoad", "gapLoad", "gapLoad",
  ]

  override func setUp() {
    super.setUp()
    continueAfterFailure = true
  }

  /// Writes each seed's trace into `directory`.
  static func writeTraces(seeds: [UInt64], into directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    for seed in seeds {
      let trace = HomeReplayTrace.record(seed: seed)
      try encoder.encode(trace).write(
        to: directory.appendingPathComponent(HomeReplayTrace.fileName(seed: seed)), options: .atomic)
    }
  }

  static func describe(_ home: SpikeStatus.HomeWorkload) -> String {
    "batches \(home.replayedBatches)/\(home.traceBatches) first page \(home.firstPage) top \(home.topInserted) late "
      + "\(home.lateInserted) appended \(home.appended) removed \(home.removed) resolved \(home.resolved) waited on "
      + "screen \(home.waitedOnScreen) held and released \(home.heldReleased) gap loads \(home.gapLoads) filled "
      + "\(home.filled) restored page \(home.restoredPage)"
  }

  @MainActor
  func testHomeReplay() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_SEEDS") ?? "1-20"
    let planned = SpikeEnvironment.seedList(seeds)
    let base =
      SpikeEnvironment.value("PROBE_REPORT_DIR").map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? FileManager.default.temporaryDirectory
    let traces = base.appendingPathComponent("home-replay-traces", isDirectory: true)
    try Self.writeTraces(seeds: planned, into: traces)
    let driver = SpikeProbeDriver(
      arguments: ["-TimelineSeeds", seeds], harness: ["-AstrenzaHomeReplay", traces.path])
    driver.launch(
      extraArguments: ["-TimelineReportName", "uitest-home-replay"] + TimelineCandidateUITests.evidenceArguments)
    let status = try driver.run(until: ["done"], timeout: ProbeRun.timeout(seeds: seeds, perSeed: 120))
    driver.attachStatus(to: self, name: "home-replay-status.json")
    driver.app.terminate()
    print(ProbeRun.summary(status, label: "home replay"))
    XCTAssertEqual(status.scenario, "home")
    XCTAssertEqual(status.plannedSeeds, planned, "planned seeds")
    XCTAssertEqual(status.seeds.map(\.seed), planned, "measured seeds")
    XCTAssertEqual(status.state, "done")
    XCTAssertTrue(status.passed, "the home replay did not pass")
    var waited = 0
    for seed in status.seeds {
      let label = "seed \(seed.seed)"
      XCTAssertTrue(seed.passed, "\(label): \(ProbeRun.failures(seed))")
      XCTAssertNil(seed.setupError, label)
      XCTAssertEqual(seed.plannedPhases, Self.expectedPhases, label)
      XCTAssertEqual(seed.phases.map(\.kind), Self.expectedPhases, label)
      for phase in seed.phases {
        let step = "\(label) step \(phase.stepIndex) [\(phase.kind)]"
        XCTAssertEqual(phase.status, "passed", "\(step): \(phase.failures + phase.inconclusive)")
        XCTAssertNil(phase.skipped, step)
        XCTAssertGreaterThan(phase.sampleCount ?? 0, 0, step)
        XCTAssertGreaterThanOrEqual(phase.coveredFrames ?? 0, phase.expectedFrames ?? .max, step)
        XCTAssertTrue(phase.requirements.allSatisfy(\.met), "\(step): \(phase.requirements.filter { !$0.met })")
        if phase.isInteraction { XCTAssertTrue(phase.delivered, "\(step) not delivered") }
      }
      guard let home = seed.home else {
        XCTFail("\(label): no home workload")
        continue
      }
      print("home replay \(label): \(Self.describe(home))")
      XCTAssertTrue(home.problems.isEmpty, "\(label): \(home.problems)")
      let unmet = home.requirements.filter { !$0.met }.map(\.name)
      XCTAssertTrue(unmet.isEmpty, "\(label): \(unmet)")
      waited += home.waitedOnScreen
    }
    // Across the seeds, R11 was exercised on screen, not only passed: late changes waited until they were shown.
    XCTAssertGreaterThan(waited, 0, "no late change waited on screen")
  }
}
