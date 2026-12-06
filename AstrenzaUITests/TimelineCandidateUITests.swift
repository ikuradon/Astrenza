import XCTest

/// The candidate gate (strict): the anchor probe on the implementation under test (`TIMELINE_IMPL`,
/// skipped when unset), every seed of `TIMELINE_SEEDS` (default `1-20`) through the full scenario, then a
/// cold relaunch restore per seed. Green only when the run is the named implementation, the exact
/// seeds, the full scenario's steps in order per seed with every phase passed (no skipped, inconclusive or
/// filtered phase) and every committed frame sampled, every real interaction delivered and measured,
/// every required mutation observed, the sampling order verified while scrolling, and every seed
/// restored cold in a launch that finished, measured the restore and verified its observer order. The
/// same checks as `scripts/spike-report.py --strict-candidate`.
final class TimelineCandidateUITests: XCTestCase {
  /// The full scenario's steps in order (`SpikeScenario.fullSteps`): step index = position.
  static let expectedPhases = [
    "idle", "resolves", "resolves", "topInserts", "expandBelowAnchor", "scriptedScroll", "drag", "fling",
    "gapLoad", "dynamicType", "dynamicType", "mute", "resolves", "relaunchRestore",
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
    XCTAssertTrue(status.passed, "the probe report did not pass")
    XCTAssertTrue(status.observerOrder.samplingAfterCommitVerified, "probe sampled before a commit")
    XCTAssertTrue(status.observerOrder.verifiedDuringScroll, "probe order not verified while scrolling")
    for seed in status.seeds {
      checkSeed(seed)
    }
    for seed in planned {
      let launch = try ProbeRun.coldRestore(implementation: implementation, seed: seed, testCase: self)
      let label = "restore of seed \(seed)"
      XCTAssertEqual(launch.state, "done", label)
      XCTAssertTrue(launch.passed, label)
      XCTAssertTrue(launch.observerOrder.samplingAfterCommitVerified, "\(label): observer order not verified")
      let restored = try XCTUnwrap(launch.seeds.first, "\(label) did not report")
      XCTAssertTrue(restored.coldLaunch, "\(label) was not cold")
      XCTAssertNil(restored.setupError, label)
      XCTAssertEqual(
        restored.phases.map { "\($0.stepIndex) \($0.kind)" },
        ["\(Self.expectedPhases.count - 1) relaunchRestore"], label)
      for phase in restored.phases { checkMeasured(phase, label: label) }
      XCTAssertTrue(restored.passed, "\(label): \(ProbeRun.failures(restored))")
    }
  }

  /// A measured phase: passed, sampled, every committed frame covered, requirements observed.
  private func checkMeasured(_ phase: SpikeStatus.Phase, label step: String) {
    XCTAssertNil(phase.skipped, "\(step) was not measured")
    XCTAssertEqual(phase.status, "passed", "\(step): \(phase.failures + phase.inconclusive)")
    XCTAssertGreaterThan(phase.sampleCount ?? 0, 0, "\(step) has no samples")
    XCTAssertGreaterThan(phase.expectedFrames ?? 0, 0, "\(step) committed no frame")
    XCTAssertGreaterThanOrEqual(phase.coveredFrames ?? 0, phase.expectedFrames ?? .max, "\(step) frame coverage")
    for requirement in phase.requirements {
      XCTAssertTrue(requirement.met, "\(step) required but not observed: \(requirement.name)")
    }
  }

  private func checkSeed(_ seed: SpikeStatus.Seed) {
    let label = "seed \(seed.seed)"
    XCTAssertTrue(seed.passed, "\(label): \(ProbeRun.failures(seed))")
    XCTAssertNil(seed.setupError, label)
    XCTAssertTrue(seed.restorePending, "\(label) saved no relaunch checkpoint")
    XCTAssertEqual(seed.plannedPhases, Self.expectedPhases, "\(label) plan")
    XCTAssertEqual(
      seed.phases.map { "\($0.stepIndex) \($0.kind)" },
      Self.expectedPhases.enumerated().map { "\($0.offset) \($0.element)" }, "\(label) ordered steps")
    for phase in seed.phases {
      let step = "\(label) step \(phase.stepIndex) [\(phase.kind)]"
      if phase.kind == "relaunchRestore" {
        XCTAssertEqual(phase.skipped, "measured after relaunch", step)
        continue
      }
      checkMeasured(phase, label: step)
      if phase.isInteraction {
        XCTAssertTrue(phase.delivered, "\(step) was not delivered")
        XCTAssertGreaterThan(phase.travel ?? 0, 30, "\(step) did not scroll")
      }
    }
  }
}
