import XCTest

/// The candidate gate (strict): the anchor probe on the implementation under test (`TIMELINE_IMPL`,
/// skipped when unset), every seed of `TIMELINE_SEEDS` (default `1-20`) through the full scenario, then a
/// cold relaunch restore per seed. Green only when the run is the named implementation, the exact
/// seeds, the full phase inventory per seed with every phase passed (no skipped, inconclusive or
/// filtered phase), every real interaction delivered and measured, every required mutation observed,
/// the sampling order verified while scrolling, and every seed restored cold.
final class TimelineCandidateUITests: XCTestCase {
  /// Phase kinds every seed of the full scenario must run.
  static let requiredPhases: Set<String> = [
    "idle", "resolves", "topInserts", "expandBelowAnchor", "scriptedScroll", "drag", "fling", "gapLoad",
    "dynamicType", "mute", "relaunchRestore",
  ]

  override func setUp() {
    super.setUp()
    continueAfterFailure = true
  }

  @MainActor
  func testAnchorProbe() throws {
    guard let implementation = SpikeEnvironment.value("TIMELINE_IMPL") else {
      throw XCTSkip("set TIMELINE_IMPL to run the anchor probe on an implementation")
    }
    let seeds = SpikeEnvironment.value("TIMELINE_SEEDS") ?? "1-20"
    let scenario = SpikeEnvironment.value("TIMELINE_SCENARIO") ?? "full"
    XCTAssertEqual(scenario, "full", "the candidate gate runs the full scenario only")
    let planned = SpikeEnvironment.seedList(seeds)
    let driver = SpikeProbeDriver(
      arguments: ProbeRun.arguments(implementation: implementation, scenario: "full", seeds: seeds))
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-probe-\(implementation)"])
    let status = try driver.run(
      until: ["done", "awaitingRelaunch"], timeout: ProbeRun.timeout(seeds: seeds, perSeed: 150))
    driver.attachStatus(to: self, name: "probe-\(implementation)-status.json")
    driver.app.terminate()
    print(ProbeRun.summary(status, label: "candidate"))
    XCTAssertEqual(status.implementation, implementation, "implementation under test")
    XCTAssertEqual(status.scenario, "full")
    XCTAssertNil(status.phaseFilter, "a candidate run never filters phases")
    XCTAssertEqual(status.plannedSeeds, planned, "planned seeds")
    XCTAssertEqual(status.seeds.map(\.seed), planned, "measured seeds")
    XCTAssertEqual(status.state, "awaitingRelaunch", "no relaunch checkpoints were saved")
    XCTAssertTrue(status.observerOrder.samplingAfterCommitVerified, "probe sampled before a commit")
    XCTAssertTrue(status.observerOrder.verifiedDuringScroll, "probe order not verified while scrolling")
    for seed in status.seeds {
      checkSeed(seed)
    }
    for seed in planned {
      let restored = try XCTUnwrap(
        ProbeRun.coldRestore(implementation: implementation, seed: seed, testCase: self),
        "restore of seed \(seed) did not report")
      XCTAssertTrue(restored.coldLaunch, "restore of seed \(seed) was not cold")
      XCTAssertEqual(restored.phases.map(\.kind), ["relaunchRestore"], "restore of seed \(seed)")
      XCTAssertGreaterThan(restored.phases.first?.sampleCount ?? 0, 0, "restore of seed \(seed) was not measured")
      XCTAssertTrue(restored.passed, "restore seed \(seed): \(ProbeRun.failures(restored))")
    }
  }

  private func checkSeed(_ seed: SpikeStatus.Seed) {
    let label = "seed \(seed.seed)"
    XCTAssertTrue(seed.passed, "\(label): \(ProbeRun.failures(seed))")
    XCTAssertNil(seed.setupError, label)
    XCTAssertTrue(seed.restorePending, "\(label) saved no relaunch checkpoint")
    let missing = Self.requiredPhases.subtracting(seed.plannedPhases)
    XCTAssertTrue(missing.isEmpty, "\(label) does not plan \(missing.sorted())")
    XCTAssertEqual(seed.phases.map(\.kind), seed.plannedPhases, "\(label) phase inventory")
    for phase in seed.phases {
      let step = "\(label) step \(phase.stepIndex) [\(phase.kind)]"
      if phase.kind == "relaunchRestore" {
        XCTAssertEqual(phase.skipped, "measured after relaunch", step)
        continue
      }
      XCTAssertNil(phase.skipped, "\(step) was not measured")
      XCTAssertEqual(phase.status, "passed", "\(step): \(phase.failures + phase.inconclusive)")
      XCTAssertGreaterThan(phase.sampleCount ?? 0, 0, "\(step) has no samples")
      XCTAssertGreaterThanOrEqual(phase.coveredFrames ?? 0, phase.expectedFrames ?? .max, "\(step) frame coverage")
      for requirement in phase.requirements {
        XCTAssertTrue(requirement.met, "\(step) required but not observed: \(requirement.name)")
      }
      if phase.isInteraction {
        XCTAssertTrue(phase.delivered, "\(step) was not delivered")
        XCTAssertGreaterThan(phase.travel ?? 0, 30, "\(step) did not scroll")
      }
    }
  }
}
