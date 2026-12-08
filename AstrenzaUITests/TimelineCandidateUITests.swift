import XCTest

/// The candidate gate (strict): the anchor probe on the implementation under test (`TIMELINE_IMPL`,
/// skipped when unset), every seed of `TIMELINE_SEEDS` (default `1-20`) through the full scenario, then a
/// cold relaunch restore per seed. Green only when the run is the named implementation, the exact
/// seeds, the full scenario's steps in order per seed with every phase passed (no skipped, inconclusive or
/// filtered phase) and every committed frame sampled, every real interaction delivered and measured,
/// every required mutation observed, the sampling order verified while scrolling, and every seed
/// restored cold in a launch that finished, measured the restore and verified its observer order. The
/// same checks as `scripts/spike-report.py --strict-candidate`, which also checks the evidence against the
/// dumped samples. Every launch dumps its samples and the implementation's diagnostics into its report
/// files (`PROBE_REPORT_DIR`, uploaded by CI).
final class TimelineCandidateUITests: XCTestCase {
  /// The full scenario's steps in order (`SpikeScenario.fullSteps`): step index = position.
  static let expectedPhases = [
    "idle", "resolves", "resolves", "topInserts", "expandBelowAnchor", "scriptedScroll", "drag", "fling",
    "gapLoad", "dynamicType", "dynamicType", "mute", "resolves", "relaunchRestore",
  ]

  /// Evidence every launch keeps: raw samples and the implementation's own diagnostics log.
  static let evidenceArguments = ["-TimelineDumpSamples", "YES", "-TimelineCollectionDiagnostics", "YES"]

  /// Requirement kinds by name (the first capture is the request id where the mutation is tagged).
  static let evidenceKinds: [String: String] = [
    "growth": #"growth .+ \(request (\d+)\) applied, presented and observed"#,
    "topInsert": #"top insert of \d+ \(request (\d+)\) applied and presented"#,
    "allTopInserts": #"every top insert applied in a sampled frame"#,
    "expand": #"expand \S+ \(request (\d+)\) presented and grows the visible row"#,
    "gap": #"gap \S+ \(request (\d+)\) loaded with \d+ rows in a sampled frame"#,
    "dynamicType": #"Dynamic Type \S+ changed an observed row height"#,
    "mute": #"mute of \S+'s author \(request (\d+)\) applied, presented and dimmed"#,
    "secondary": #"secondary anchor picked"#,
    "lateInsertOffScreen": #"late insert below \S+ off screen \(request (\d+)\) applied at once"#,
    "lateRemovalOffScreen": #"late removal of \S+ off screen \(request (\d+)\) applied at once"#,
    "lateInsertOnScreen": #"late insert below \S+ on screen \(request (\d+)\) waited to the phase end"#,
    "lateRemovalOnScreen": #"late removal of \S+ on screen \(request (\d+)\) waited to the phase end"#,
  ]

  /// Minimum met requirements per step of the full scenario, independent of what the report lists
  /// (`spike-report.py` `STEP_EVIDENCE` and `SECONDARY_STEPS`).
  static let stepEvidence: [Int: [String: Int]] = [
    0: ["secondary": 1], 1: ["growth": 3, "secondary": 1], 2: ["growth": 2],
    3: ["topInsert": 1, "allTopInserts": 1, "secondary": 1], 4: ["expand": 1], 5: ["growth": 3], 6: ["growth": 1],
    7: ["growth": 1], 8: ["gap": 1, "secondary": 1], 9: ["dynamicType": 1], 10: ["dynamicType": 1],
    11: ["mute": 1, "secondary": 1],
    12: [
      "growth": 2, "secondary": 1, "lateInsertOffScreen": 1, "lateRemovalOffScreen": 1, "lateInsertOnScreen": 1,
      "lateRemovalOnScreen": 1,
    ],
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
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-probe-\(implementation)"] + Self.evidenceArguments)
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
      let launch = try ProbeRun.coldRestore(
        implementation: implementation, seed: seed, testCase: self, extraArguments: Self.evidenceArguments)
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
      checkEvidence(phase, label: step)
      if phase.isInteraction {
        XCTAssertTrue(phase.delivered, "\(step) was not delivered")
        XCTAssertGreaterThan(phase.travel ?? 0, 30, "\(step) did not scroll")
      }
      if phase.kind == "fling" { checkHold(phase, label: step) }
    }
  }

  /// Fling: the momentum hold held growth and released all of it after the momentum, inside the phase
  /// (`scripts/check_hold.py` re-derives the same from the report).
  private func checkHold(_ phase: SpikeStatus.Phase, label step: String) {
    guard let hold = phase.hold else {
      XCTFail("\(step) has no hold evidence")
      return
    }
    XCTAssertGreaterThan(hold.held, 0, "\(step): no growth was held")
    XCTAssertEqual(hold.released, hold.held, "\(step): held and released growth differ")
    XCTAssertEqual(hold.releasedWhileDecelerating, 0, "\(step): held growth released while decelerating")
    XCTAssertEqual(hold.pendingAtEnd, 0, "\(step): held growth pending at the phase end")
    XCTAssertFalse(hold.releaseSamples.isEmpty, "\(step): no release presented in the phase")
    XCTAssertEqual(hold.releaseReasons.count, hold.releaseSamples.count, "\(step): release records")
    XCTAssertTrue(
      hold.releaseReasons.allSatisfy { ["stopped", "touch"].contains($0) }, "\(step): \(hold.releaseReasons)")
    XCTAssertTrue(
      hold.releaseSamples.allSatisfy { $0 >= 0 && $0 < (phase.sampleCount ?? 0) },
      "\(step): release outside the samples")
  }

  /// The step's workload evidence: at least the scenario's number of met requirements of each kind, each
  /// tagged request counted once.
  private func checkEvidence(_ phase: SpikeStatus.Phase, label step: String) {
    let met = phase.requirements.filter(\.met).map(\.name)
    var requests: [Int] = []
    for (kind, minimum) in Self.stepEvidence[phase.stepIndex] ?? [:] {
      guard let pattern = Self.evidenceKinds[kind], let regex = try? NSRegularExpression(pattern: "^\(pattern)$")
      else {
        XCTFail("\(step): unknown evidence kind \(kind)")
        continue
      }
      let matches = met.compactMap { name in
        regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)).map { (name, $0) }
      }
      XCTAssertGreaterThanOrEqual(matches.count, minimum, "\(step): met \(kind) requirements")
      for (name, match) in matches where match.numberOfRanges > 1 {
        if let range = Range(match.range(at: 1), in: name), let request = Int(name[range]) { requests.append(request) }
      }
    }
    XCTAssertEqual(Set(requests).count, requests.count, "\(step): a request is counted twice")
  }
}
