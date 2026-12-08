import XCTest

/// Smoke and negative-control tests of the anchor probe (plan 4.5 d). They run on the naive list and
/// prove the probe: it fails missing anchoring, passes real drags and flings without height changes,
/// flags injected faults, and fails a restore that shows other content first; and on the collection list with
/// its anchor pick broken (`wrongPick`), which the static phases must fail. The candidate gate is
/// `TimelineCandidateUITests`. Configuration comes from the environment (pass it to `xcodebuild test`
/// with the `TEST_RUNNER_` prefix, or via `make test-ui`):
/// - `TIMELINE_NEGATIVE_SEEDS` (default `1-2`), `TIMELINE_STATIC_SEEDS` (default `1-5`),
///   `TIMELINE_RESTORE_SEEDS` (default `1-3`), `TIMELINE_FAULT_SEEDS` (default `1-2`),
///   `TIMELINE_WRONG_PICK_SEEDS` (default `1-2`),
///   `TIMELINE_FAULTS` (comma-separated subset of the fault matrix; default all), `TIMELINE_TIME_SCALE`
/// - `PROBE_REPORT_DIR`: simulator only, a directory where the app also writes its full report files
final class TimelineProbeUITests: XCTestCase {
  /// Fault, the phases it runs in (naive static scenario), and whether it must fail (a tagged fault, one
  /// whose commit is also tagged as a layout change, must never pass but may be inconclusive).
  struct FaultCase {
    let fault: String
    let phases: String
    let mustFail: Bool

    init(_ fault: String, _ phases: String, _ mustFail: Bool) {
      (self.fault, self.phases, self.mustFail) = (fault, phases, mustFail)
    }
  }

  static let faultMatrix: [FaultCase] = [
    FaultCase("transient:2@idle", "idle", true),
    FaultCase("coverage:2@idle", "idle", true),
    FaultCase("transient:2@handoff", "idle,drag,fling", true),
    FaultCase("transient:2@lift", "idle,fling", true),
    FaultCase("permanent:1.5@lift", "idle,fling", true),
    FaultCase("permanent:13.33@lift", "idle,fling", true),
    FaultCase("permanent:-13.33@lift", "idle,fling", true),
    FaultCase("tagged-permanent:13.33@lift", "idle,fling", false),
    FaultCase("transient:2@lift+1", "idle,fling", true),
    FaultCase("permanent:1.5@lift+1", "idle,fling", true),
    FaultCase("transient:2@fling", "idle,fling", true),
    FaultCase("permanent:1.5@fling", "idle,fling", true),
    FaultCase("permanent:5@first", "idle,drag,fling", true),
    FaultCase("permanent:-5@first", "idle,drag,fling", true),
    FaultCase("tagged-permanent:5@first", "idle,drag,fling", false),
    FaultCase("permanent:5@incoming", "idle,drag,fling", true),
    FaultCase("permanent:-5@incoming", "idle,drag,fling", true),
  ]

  override func setUp() {
    super.setUp()
    continueAfterFailure = true
  }

  /// Negative control: the naive list (no anchoring) must fail the growth/insert scenario clearly.
  @MainActor
  func testNaiveFailsGrowthScenario() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_NEGATIVE_SEEDS") ?? "1-2"
    let driver = SpikeProbeDriver(
      arguments: ProbeRun.arguments(implementation: "naive", scenario: "full", seeds: seeds))
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-negative-control"])
    defer { driver.attachStatus(to: self, name: "negative-control-status.json") }
    let status = try driver.run(
      until: ["done", "awaitingRelaunch"], timeout: ProbeRun.timeout(seeds: seeds, perSeed: 150))
    print(ProbeRun.summary(status, label: "negative control"))
    XCTAssertTrue(status.observerOrder.verifiedDuringScroll, "probe order not verified while scrolling")
    XCTAssertEqual(status.seeds.map(\.seed), SpikeEnvironment.seedList(seeds))
    for seed in status.seeds {
      XCTAssertFalse(seed.passed, "naive must fail the probe (seed \(seed.seed))")
      let lostAnchor = seed.phases.contains { phase in
        phase.failures.contains { $0.contains("missingAnchor") || $0.contains("anchorLeftViewport") }
      }
      XCTAssertTrue(
        seed.maxDeviation > 10 || lostAnchor,
        "naive failure must be well above 1 pt (seed \(seed.seed), max \(seed.maxDeviation) pt)")
      // Every phase that holds a secondary anchor found one (also the gap load, whose top is pinned).
      for phase in seed.phases {
        for requirement in phase.requirements where requirement.name == "secondary anchor picked" {
          XCTAssertTrue(requirement.met, "seed \(seed.seed) step \(phase.stepIndex) [\(phase.kind)] has no secondary")
        }
      }
      for phase in seed.phases where phase.kind == "gapLoad" && (phase.sampleCount ?? 0) > 0 {
        XCTAssertTrue(
          phase.requirements.contains { $0.name == "secondary anchor picked" },
          "seed \(seed.seed) gap load did not hold a secondary anchor")
      }
    }
  }

  /// Negative control for the collection list's own anchor pick (decision 0002, M2b-6a): with the `wrongPick`
  /// mutant (changes compensated against the row two below rule R6's), the static phases (resolves, expand,
  /// Dynamic Type) must fail every seed, the Dynamic Type change by more than 1 pt. The harness places the list with
  /// jumps that hold no restored reference; one that did would stand in for the pick and blind these phases (the
  /// M2b-1a review), and this control would then pass the mutant.
  @MainActor
  func testWrongPickFailsStaticPhases() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_WRONG_PICK_SEEDS") ?? "1-2"
    var base = ProbeRun.arguments(implementation: "collection", scenario: "full", seeds: seeds)
    base += [
      "-TimelinePhases", "resolves,expandBelowAnchor,dynamicType", "-TimelineCollectionMutant", "wrongPick",
    ]
    let driver = SpikeProbeDriver(arguments: base)
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-wrong-pick"])
    defer { driver.attachStatus(to: self, name: "wrong-pick-status.json") }
    let status = try driver.run(until: ["done"], timeout: ProbeRun.timeout(seeds: seeds, perSeed: 150))
    print(ProbeRun.summary(status, label: "wrong pick"))
    XCTAssertEqual(status.implementation, "collection")
    XCTAssertEqual(status.seeds.map(\.seed), SpikeEnvironment.seedList(seeds))
    for seed in status.seeds {
      let label = "wrongPick seed \(seed.seed)"
      XCTAssertNil(seed.setupError, label)
      XCTAssertFalse(seed.passed, "\(label) passed")
      XCTAssertEqual(
        Set(seed.phases.map(\.kind)), ["resolves", "expandBelowAnchor", "dynamicType"], "\(label) phases")
      let dynamicType = seed.phases.filter { $0.kind == "dynamicType" }
      XCTAssertTrue(
        dynamicType.contains { $0.status == "failed" && ($0.maxDeviation ?? 0) > 1 },
        "\(label): the Dynamic Type change passed with the broken pick "
          + "(\(dynamicType.map { "\($0.status) \($0.maxDeviation ?? 0) pt" }))")
      for phase in seed.phases {
        print("\(label) step \(phase.stepIndex) [\(phase.kind)]: \(phase.status), max \(phase.maxDeviation ?? 0) pt")
      }
    }
  }

  /// No false positives: without height changes, the naive list passes real drags and flings. Every
  /// interaction must be delivered and measured; inconclusive attempts are reported (never a pass).
  @MainActor
  func testNaivePassesStaticScenario() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_STATIC_SEEDS") ?? "1-5"
    let driver = SpikeProbeDriver(
      arguments: ProbeRun.arguments(implementation: "naive", scenario: "staticOnly", seeds: seeds))
    // Raw samples: this run is the calibration ground truth for real drags and flings.
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-static", "-TimelineDumpSamples", "YES"])
    defer { driver.attachStatus(to: self, name: "static-status.json") }
    let status = try driver.run(until: ["done"], timeout: ProbeRun.timeout(seeds: seeds, perSeed: 150))
    print(ProbeRun.summary(status, label: "static"))
    XCTAssertTrue(status.observerOrder.verifiedDuringScroll, "probe order not verified while scrolling")
    XCTAssertEqual(status.seeds.map(\.seed), SpikeEnvironment.seedList(seeds))
    for seed in status.seeds {
      XCTAssertTrue(seed.passed, "static scenario must pass (seed \(seed.seed)): \(ProbeRun.failures(seed))")
      XCTAssertEqual(seed.phases.map(\.kind), seed.plannedPhases, "seed \(seed.seed) phase inventory")
      let interactions = seed.phases.filter(\.isInteraction)
      XCTAssertTrue(interactions.contains { $0.kind == "drag" }, "seed \(seed.seed) has no drag")
      XCTAssertTrue(interactions.contains { $0.kind == "fling" }, "seed \(seed.seed) has no fling")
      for phase in interactions {
        let label = "seed \(seed.seed) step \(phase.stepIndex) [\(phase.kind)]"
        XCTAssertNil(phase.skipped, "\(label) was not measured")
        XCTAssertTrue(phase.delivered, "\(label) was not delivered")
        XCTAssertGreaterThan(phase.travel ?? 0, 30, "\(label) did not scroll")
        for attempt in phase.attempts {
          print("\(label) repeated attempt: \(attempt.inconclusive.joined(separator: "; "))")
        }
      }
    }
  }

  /// Live sensitivity: each fault of the matrix, injected on the naive static scenario, must turn every
  /// seed into a non-pass, with at least one failure outside a hitch window, flagged within 3 samples of
  /// the injection. An injection in a hitch window is reported, and the harness injects again in the
  /// next interaction, as after an inconclusive or undetected injection.
  @MainActor
  func testFaultsAreFlagged() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_FAULT_SEEDS") ?? "1-2"
    let selected = SpikeEnvironment.value("TIMELINE_FAULTS").map { Set($0.split(separator: ",").map(String.init)) }
    for entry in Self.faultMatrix where selected?.contains(entry.fault) ?? true {
      try runFault(entry.fault, phases: entry.phases, mustFail: entry.mustFail, seeds: seeds)
    }
  }

  /// One launch of the fault matrix entry `fault`.
  @MainActor
  private func launchFault(_ fault: String, phases: String, seeds: String, name: String) throws -> SpikeStatus {
    var base = ProbeRun.arguments(implementation: "naive", scenario: "staticOnly", seeds: seeds)
    base += ["-TimelinePhases", phases, "-TimelineFault", fault]
    let driver = SpikeProbeDriver(arguments: base)
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-fault-\(name)", "-TimelineDumpSamples", "YES"])
    defer {
      driver.attachStatus(to: self, name: "fault-\(name)-status.json")
      driver.app.terminate()
    }
    return try driver.run(until: ["done"], timeout: ProbeRun.timeout(seeds: seeds, perSeed: 120))
  }

  @MainActor
  private func runFault(_ fault: String, phases: String, mustFail: Bool, seeds: String) throws {
    let name = fault.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "@", with: "-")
    var status = try launchFault(fault, phases: phases, seeds: seeds, name: name)
    // A seed whose unmeasured setup failed (the naive control did not show its start row after a cold
    // launch) measured nothing, so no fault could be injected: the launch is repeated once, and every check
    // below applies to the repeat. A setup error in the repeat fails the test like any other seed.
    let setupErrors = status.seeds.filter { $0.setupError != nil }
    if !setupErrors.isEmpty {
      print(
        "fault \(fault): setup error in seeds \(setupErrors.map(\.seed)) (\(setupErrors.compactMap(\.setupError))); "
          + "launching again")
      status = try launchFault(fault, phases: phases, seeds: seeds, name: "\(name)-relaunch")
    }
    XCTAssertEqual(status.seeds.map(\.seed), SpikeEnvironment.seedList(seeds), fault)
    for seed in status.seeds {
      let label = "\(fault) seed \(seed.seed)"
      XCTAssertNil(seed.setupError, "\(label): setup failed in the repeated launch")
      XCTAssertFalse(seed.passed, "\(label) passed")
      let faulted = (seed.phases + seed.phases.flatMap(\.attempts)).filter { $0.fault != nil }
      XCTAssertFalse(faulted.isEmpty, "\(label): the fault was never injected")
      for phase in faulted {
        guard let injected = phase.fault else { continue }
        print(
          "fault \(label) step \(phase.stepIndex) [\(phase.kind)]: sample \(injected.sampleIndex), hitch window "
            + "\(injected.inHitchWindow), \(injected.verdict) at \(injected.detectedAtSample.map(String.init) ?? "none"), "
            + "max \(phase.maxDeviation ?? 0) pt, excused \(phase.excusedSamples ?? 0), "
            + "envelope \(phase.maxEnvelopeWidth ?? 0) pt")
        // Inside a hitch window a fault may stay inside the approved envelope (reported); the harness
        // then injects it again in the next fling, and the seed must still not pass.
        if !injected.inHitchWindow {
          XCTAssertNotEqual(injected.verdict, "passed", "\(label) step \(phase.stepIndex) passed")
        }
      }
      guard mustFail else { continue }
      // Detected: a failure at or after the injection (a phase can also fail earlier for another reason;
      // the harness then injects again).
      let outside = faulted.filter {
        $0.fault?.inHitchWindow == false && $0.fault?.verdict == "failed" && $0.fault?.detectedAtSample != nil
      }
      XCTAssertFalse(outside.isEmpty, "\(label): no failure outside a hitch window (\(faulted.count) injected)")
      for phase in outside {
        guard let injected = phase.fault else { continue }
        guard let flaggedAt = injected.detectedAtSample else { continue }
        XCTAssertLessThanOrEqual(flaggedAt, injected.sampleIndex + 3, "\(label) flagged late at sample \(flaggedAt)")
      }
    }
  }

  /// Relaunch restore control: one checkpoint launch for all seeds, then a cold relaunch per seed. The
  /// naive list restores row-level only (it shows the top first, then scrolls to the saved row), so every
  /// seed must fail with `restoreShowedOtherContentFirst`; any other implementation must pass.
  @MainActor
  func testRestore() throws {
    let implementation = SpikeEnvironment.value("TIMELINE_IMPL") ?? "naive"
    let seeds = SpikeEnvironment.value("TIMELINE_RESTORE_SEEDS") ?? "1-3"
    var base = ProbeRun.arguments(implementation: implementation, scenario: "full", seeds: seeds)
    base += ["-TimelinePhases", "relaunchRestore"]
    let driver = SpikeProbeDriver(arguments: base)
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-checkpoint-\(implementation)"])
    let saved = try driver.run(
      until: ["done", "awaitingRelaunch"], timeout: ProbeRun.timeout(seeds: seeds, perSeed: 30))
    driver.attachStatus(to: self, name: "checkpoint-\(implementation)-status.json")
    XCTAssertEqual(saved.state, "awaitingRelaunch", "no checkpoint was saved")
    driver.app.terminate()
    for seedNumber in SpikeEnvironment.seedList(seeds) {
      let launch = try ProbeRun.coldRestore(implementation: implementation, seed: seedNumber, testCase: self)
      XCTAssertTrue(launch.observerOrder.samplingAfterCommitVerified, "restore of seed \(seedNumber): observer order")
      let seed = try XCTUnwrap(launch.seeds.first, "restore of seed \(seedNumber) did not report")
      let phase = seed.phases.first { $0.kind == "relaunchRestore" }
      XCTAssertTrue(seed.coldLaunch, "restore of seed \(seed.seed) was not cold")
      XCTAssertGreaterThan(phase?.sampleCount ?? 0, 0, "restore of seed \(seed.seed) was not measured")
      print("\(implementation) restore seed \(seed.seed): \(seed.passed ? "pass" : "FAIL") \(ProbeRun.failures(seed))")
      if implementation == "naive" {
        XCTAssertFalse(seed.passed, "naive restore must fail (seed \(seed.seed))")
        XCTAssertTrue(
          phase?.failures.contains { $0.contains("restoreShowedOtherContentFirst") } ?? false,
          "naive restore seed \(seed.seed) must fail on other content shown first: \(ProbeRun.failures(seed))")
      } else {
        XCTAssertTrue(seed.passed, "restore seed \(seed.seed): \(ProbeRun.failures(seed))")
      }
    }
  }
}
