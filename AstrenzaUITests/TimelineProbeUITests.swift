import XCTest

/// Anchor probe tests for the timeline row-stability spike (plan 4.5 d). Configuration comes from the
/// environment (pass it to `xcodebuild test` with the `TEST_RUNNER_` prefix, or via `make test-ui`):
/// - `TIMELINE_IMPL`: implementation for `testAnchorProbe` (skipped when unset) and `testRestore`
/// - `TIMELINE_SEEDS` (default `1-20`), `TIMELINE_SCENARIO` (default `full`), `TIMELINE_TIME_SCALE` (default 1)
/// - `TIMELINE_NEGATIVE_SEEDS` (default `1-2`), `TIMELINE_STATIC_SEEDS` (default `1-5`),
///   `TIMELINE_RESTORE_SEEDS` (default `1-3`), `TIMELINE_FAULT_SEEDS` (default `1-3`)
/// - `PROBE_REPORT_DIR`: simulator only, a directory where the app also writes its full report files
final class TimelineProbeUITests: XCTestCase {
  private let timeScale = SpikeEnvironment.value("TIMELINE_TIME_SCALE") ?? "1"

  override func setUp() {
    super.setUp()
    continueAfterFailure = true
  }

  /// Negative control: the naive list (no anchoring) must fail the growth/insert scenario clearly.
  @MainActor
  func testNaiveFailsGrowthScenario() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_NEGATIVE_SEEDS") ?? "1-2"
    let driver = SpikeProbeDriver(arguments: arguments(implementation: "naive", scenario: "full", seeds: seeds))
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-negative-control"])
    defer { driver.attachStatus(to: self, name: "negative-control-status.json") }
    let status = try driver.run(until: ["done", "awaitingRelaunch"], timeout: timeout(seeds: seeds, perSeed: 150))
    XCTAssertTrue(status.observerOrder.samplingAfterCommitVerified, "probe sampled before a commit")
    XCTAssertEqual(status.seeds.count, SpikeEnvironment.seedCount(seeds))
    for seed in status.seeds {
      XCTAssertFalse(seed.passed, "naive must fail the probe (seed \(seed.seed))")
      let lostAnchor = seed.phases.contains { phase in
        phase.failures.contains { $0.contains("missingAnchor") || $0.contains("anchorLeftViewport") }
      }
      XCTAssertTrue(
        seed.maxDeviation > 10 || lostAnchor,
        "naive failure must be well above 1 pt (seed \(seed.seed), max \(seed.maxDeviation) pt)")
    }
  }

  /// No false positives: without height changes, the naive list passes real drags and flings.
  @MainActor
  func testNaivePassesStaticScenario() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_STATIC_SEEDS") ?? "1-5"
    let driver = SpikeProbeDriver(arguments: arguments(implementation: "naive", scenario: "staticOnly", seeds: seeds))
    // Raw samples: this run is the calibration ground truth for real drags and flings.
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-static", "-TimelineDumpSamples", "YES"])
    defer { driver.attachStatus(to: self, name: "static-status.json") }
    let status = try driver.run(until: ["done"], timeout: timeout(seeds: seeds, perSeed: 120))
    XCTAssertTrue(status.observerOrder.samplingAfterCommitVerified, "probe sampled before a commit")
    XCTAssertEqual(status.seeds.count, SpikeEnvironment.seedCount(seeds))
    for seed in status.seeds {
      XCTAssertTrue(seed.passed, "static scenario must pass (seed \(seed.seed)): \(failures(seed))")
      for phase in seed.phases where phase.kind == "drag" || phase.kind == "fling" {
        XCTAssertNil(phase.skipped, "seed \(seed.seed) step \(phase.stepIndex) was not measured")
        XCTAssertGreaterThan(
          phase.travel ?? 0, 30, "seed \(seed.seed) step \(phase.stepIndex) [\(phase.kind)] did not scroll")
      }
    }
  }

  /// Live sensitivity during real flings: a 2 pt one-commit transient and a 1.5 pt permanent shift
  /// injected mid-deceleration on the naive static scenario must be flagged. An injection that lands in
  /// a hitch window can hide in the envelope by design; it is reported, and the harness injects again in
  /// the next fling, so every seed needs at least one injection outside a hitch window, and all of those
  /// must be flagged.
  @MainActor
  func testFaultDuringFlingIsFlagged() throws {
    let seeds = SpikeEnvironment.value("TIMELINE_FAULT_SEEDS") ?? "1-3"
    for fault in ["transient:2@fling", "permanent:1.5@fling"] {
      let name = fault.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "@", with: "-")
      var base = arguments(implementation: "naive", scenario: "staticOnly", seeds: seeds)
      base += ["-TimelinePhases", "idle,fling", "-TimelineFault", fault]
      let driver = SpikeProbeDriver(arguments: base)
      driver.launch(extraArguments: ["-TimelineReportName", "uitest-fault-\(name)", "-TimelineDumpSamples", "YES"])
      defer { driver.attachStatus(to: self, name: "fault-\(name)-status.json") }
      let status = try driver.run(until: ["done"], timeout: timeout(seeds: seeds, perSeed: 90))
      XCTAssertEqual(status.seeds.count, SpikeEnvironment.seedCount(seeds))
      for seed in status.seeds {
        let faulted = seed.phases.filter { $0.fault != nil }
        XCTAssertTrue(
          faulted.contains { $0.fault?.inHitchWindow == false },
          "\(fault) seed \(seed.seed): no injection outside a hitch window")
        for phase in faulted {
          guard let injected = phase.fault else { continue }
          XCTAssertEqual(phase.kind, "fling")
          print(
            "fault \(fault) seed \(seed.seed) step \(phase.stepIndex): sample \(injected.sampleIndex), hitch window "
              + "\(injected.inHitchWindow), flagged at \(injected.detectedAtSample.map { String($0) } ?? "none"), "
              + "max \(phase.maxDeviation ?? 0) pt, excused \(phase.excusedSamples ?? 0), "
              + "envelope \(phase.maxEnvelopeWidth ?? 0) pt")
          guard !injected.inHitchWindow else { continue }
          let flaggedAt = try XCTUnwrap(injected.detectedAtSample, "\(fault) seed \(seed.seed) was not flagged")
          XCTAssertLessThanOrEqual(
            flaggedAt, injected.sampleIndex + 3, "\(fault) seed \(seed.seed) flagged late at sample \(flaggedAt)")
        }
      }
      driver.app.terminate()
    }
  }

  /// The anchor probe on the implementation under test (`TIMELINE_IMPL`), all seeds, then relaunch restore.
  @MainActor
  func testAnchorProbe() throws {
    guard let implementation = SpikeEnvironment.value("TIMELINE_IMPL") else {
      throw XCTSkip("set TIMELINE_IMPL to run the anchor probe on an implementation")
    }
    let seeds = SpikeEnvironment.value("TIMELINE_SEEDS") ?? "1-20"
    let scenario = SpikeEnvironment.value("TIMELINE_SCENARIO") ?? "full"
    let driver = SpikeProbeDriver(
      arguments: arguments(implementation: implementation, scenario: scenario, seeds: seeds))
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-probe-\(implementation)"])
    let status = try driver.run(until: ["done", "awaitingRelaunch"], timeout: timeout(seeds: seeds, perSeed: 150))
    driver.attachStatus(to: self, name: "probe-\(implementation)-status.json")
    XCTAssertTrue(status.observerOrder.samplingAfterCommitVerified, "probe sampled before a commit")
    for seed in status.seeds {
      XCTAssertTrue(seed.passed, "seed \(seed.seed): \(failures(seed))")
    }
    guard status.state == "awaitingRelaunch" else { return }
    driver.app.terminate()
    driver.launch(extraArguments: [
      "-TimelineRestore", "YES", "-TimelineReportName", "uitest-restore-\(implementation)",
    ])
    let restored = try driver.run(until: ["done"], timeout: timeout(seeds: seeds, perSeed: 20))
    driver.attachStatus(to: self, name: "probe-\(implementation)-restore-status.json")
    for seed in restored.seeds {
      XCTAssertTrue(seed.passed, "restore seed \(seed.seed): \(failures(seed))")
    }
  }

  /// Relaunch restore: checkpoint, terminate, relaunch, measure. Asserts a pass for a real
  /// implementation; for the naive control (row-level restore only) it asserts that the restore was
  /// measured and reports the result.
  @MainActor
  func testRestore() throws {
    let implementation = SpikeEnvironment.value("TIMELINE_IMPL") ?? "naive"
    let seeds = SpikeEnvironment.value("TIMELINE_RESTORE_SEEDS") ?? "1-3"
    var base = arguments(implementation: implementation, scenario: "full", seeds: seeds)
    base += ["-TimelinePhases", "relaunchRestore"]
    let driver = SpikeProbeDriver(arguments: base)
    driver.launch(extraArguments: ["-TimelineReportName", "uitest-checkpoint-\(implementation)"])
    let saved = try driver.run(until: ["done", "awaitingRelaunch"], timeout: timeout(seeds: seeds, perSeed: 30))
    driver.attachStatus(to: self, name: "checkpoint-\(implementation)-status.json")
    XCTAssertEqual(saved.state, "awaitingRelaunch", "no checkpoint was saved")
    driver.app.terminate()
    driver.launch(extraArguments: [
      "-TimelineRestore", "YES", "-TimelineReportName", "uitest-restore-\(implementation)",
    ])
    let restored = try driver.run(until: ["done"], timeout: timeout(seeds: seeds, perSeed: 20))
    driver.attachStatus(to: self, name: "restore-\(implementation)-status.json")
    XCTAssertEqual(restored.seeds.count, SpikeEnvironment.seedCount(seeds))
    for seed in restored.seeds {
      let phase = seed.phases.first { $0.kind == "relaunchRestore" }
      XCTAssertGreaterThan(phase?.sampleCount ?? 0, 0, "restore of seed \(seed.seed) was not measured")
      if implementation == "naive" {
        print("naive restore seed \(seed.seed): \(seed.passed ? "pass" : "fail") \(failures(seed))")
      } else {
        XCTAssertTrue(seed.passed, "restore seed \(seed.seed): \(failures(seed))")
      }
    }
  }

  private func arguments(implementation: String, scenario: String, seeds: String) -> [String] {
    [
      "-TimelineImplementation", implementation, "-TimelineScenario", scenario, "-TimelineSeeds", seeds,
      "-TimelineTimeScale", timeScale,
    ]
  }

  private func timeout(seeds: String, perSeed: Double) -> TimeInterval {
    Double(SpikeEnvironment.seedCount(seeds)) * perSeed * max(Double(timeScale) ?? 1, 0.5) + 60
  }

  private func failures(_ seed: SpikeStatus.Seed) -> String {
    let lines = [seed.setupError].compactMap { $0 } + seed.phases.flatMap(\.failures)
    return lines.prefix(4).joined(separator: "; ")
  }
}
