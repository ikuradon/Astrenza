import XCTest

/// The harness status published by the app's hidden accessibility element (subset of the report).
struct SpikeStatus: Decodable {
  struct Request: Decodable, Equatable {
    let kind: String
    let x: Double
    let fromY: Double
    let toY: Double
    let duration: Double
    let attempt: Int?
  }

  struct Fault: Decodable {
    let sampleIndex: Int
    let inHitchWindow: Bool
    let detectedAtSample: Int?
    let verdict: String
  }

  struct Requirement: Decodable {
    let name: String
    let met: Bool
  }

  /// Fling: the list's momentum hold in the phase (`SpikeHoldEvidence`).
  struct Hold: Decodable {
    let held: Int
    let released: Int
    let releasedWhileDecelerating: Int
    let pendingAtEnd: Int
    let releaseSamples: [Int]
    let releaseReasons: [String]
  }

  struct Phase: Decodable {
    let stepIndex: Int
    let kind: String
    let status: String
    let skipped: String?
    let maxDeviation: Double?
    let sampleCount: Int?
    let coveredFrames: Int?
    let expectedFrames: Int?
    let travel: Double?
    let failures: [String]
    let inconclusive: [String]
    let excusedSamples: Int?
    let stalledSamples: Int?
    let maxEnvelopeWidth: Double?
    let handoffs: Int?
    let fault: Fault?
    let delivered: Bool
    let requirements: [Requirement]
    let attempts: [Phase]
    let hitchRetries: Int?
    let hold: Hold?

    var isInteraction: Bool { kind == "drag" || kind == "fling" }
  }

  struct Seed: Decodable {
    let seed: UInt64
    let passed: Bool
    let setupError: String?
    let plannedPhases: [String]
    let phases: [Phase]
    let restorePending: Bool
    let coldLaunch: Bool
    let seconds: Double
    /// Home replay only: what the seed's trace brought on screen.
    let home: HomeWorkload?

    var maxDeviation: Double { phases.compactMap(\.maxDeviation).max() ?? 0 }
    /// Inconclusive phases and repeated attempts (reported, never a pass).
    var inconclusiveCount: Int {
      phases.filter { $0.status == "inconclusive" }.count + phases.flatMap(\.attempts).count
    }
  }

  /// What a seed's trace brought on screen in the home replay (`HomeReplaySeedWorkload`).
  struct HomeWorkload: Decodable {
    let traceBatches: Int
    let replayedBatches: Int
    let firstPage: Int
    let topInserted: Int
    let lateInserted: Int
    let appended: Int
    let removed: Int
    let resolved: Int
    let gapLoads: Int
    let filled: Int
    let restoredPage: Int
    let waitedOnScreen: Int
    let heldReleased: Int
    let problems: [String]
    let requirements: [Requirement]
  }

  struct PostChangeStalls: Decodable {
    let changeSamples: Int
    let changeFollowedByStall: Int
    let otherSamples: Int
    let otherFollowedByStall: Int
    let ratio: Double?
  }

  struct ObserverOrder: Decodable {
    let samplingAfterCommitVerified: Bool
    let verifiedDuringScroll: Bool
    let outOfCycleCommits: Int
    let displayFramesWithoutUpdate: Int
  }

  let implementation: String
  let scenario: String
  let plannedSeeds: [UInt64]
  let phaseFilter: [String]?
  let state: String
  let request: Request?
  let currentSeed: UInt64?
  let currentStep: Int?
  let seeds: [Seed]
  let passed: Bool
  let observerOrder: ObserverOrder
  let hitchMillisecondsPerSecond: Double
  let hitchMeasuredSeconds: Double
  let secondsPerSeed: Double?
  let soakMutations: [String: Int]?
  let soakMutationsWhileScrolling: [String: Int]?
  let postChangeStalls: PostChangeStalls?

  struct InteractionCounts {
    let interactions: Int
    let repeated: Int
    /// Attempts beyond the usual three, for hitch-window inconclusives.
    let hitchRetries: Int
    let inconclusive: Int
  }

  /// Real interactions, their repeated attempts, and those still inconclusive after every attempt.
  var interactionCounts: InteractionCounts {
    let phases = seeds.flatMap(\.phases).filter(\.isInteraction)
    return InteractionCounts(
      interactions: phases.count, repeated: phases.flatMap(\.attempts).count,
      hitchRetries: phases.compactMap(\.hitchRetries).reduce(0, +),
      inconclusive: phases.filter { $0.status == "inconclusive" }.count)
  }
}

enum SpikeProbeError: Error {
  case timedOut(lastState: String)
}

/// Launches the spike harness, performs the real drags and flings it asks for, and returns its status.
@MainActor
final class SpikeProbeDriver {
  let app = XCUIApplication.inEnglish()
  private(set) var lastJSON = ""

  /// `harness`: the launch arguments that show the harness (the spike's, or the home replay's).
  init(arguments: [String], harness: [String] = ["-TimelineSpike", "YES"]) {
    var base = harness + ["-TimelineInteractive", "YES"]
    // Simulator: the app also writes its full report files here (the app's data container may not
    // survive the test run).
    if let directory = SpikeEnvironment.value("PROBE_REPORT_DIR") {
      base += ["-TimelineReportCopyDirectory", directory]
    }
    // Probe sensitivity mutant of the collection list (`late`, `partial`, `perFrameHold`); never set by CI.
    if let mutant = SpikeEnvironment.value("TIMELINE_COLLECTION_MUTANT") {
      base += ["-TimelineCollectionMutant", mutant]
    }
    // The growth-during-momentum measurement (`TimelineGrowthDuringMomentum`); never set by CI.
    if SpikeEnvironment.value("TIMELINE_GROWTH_DURING_MOMENTUM") != nil {
      base += ["-TimelineGrowthDuringMomentum", "YES"]
    }
    app.launchArguments += base + arguments
  }

  func launch(extraArguments: [String] = []) {
    let base = app.launchArguments
    app.launchArguments = base + extraArguments
    app.launch()
    app.launchArguments = base
  }

  private var statusElement: XCUIElement {
    app.descendants(matching: .any).matching(identifier: "timeline.probe.status").firstMatch
  }

  func status() -> SpikeStatus? {
    guard let json = statusElement.value as? String, let data = json.data(using: .utf8),
      let status = try? JSONDecoder().decode(SpikeStatus.self, from: data)
    else { return nil }
    lastJSON = json
    return status
  }

  /// Polls the status, performing requested interactions, until the state is one of `states`.
  func run(until states: Set<String>, timeout: TimeInterval) throws -> SpikeStatus {
    let deadline = Date().addingTimeInterval(timeout)
    var performed: [String: Int] = [:]
    var lastState = "none"
    while Date() < deadline {
      if let status = status() {
        lastState = status.state
        if states.contains(status.state) { return status }
        if let request = status.request {
          let key = "\(status.currentSeed ?? 0)/\(status.currentStep ?? 0)/\(request.attempt ?? 1)"
          let attempts = performed[key, default: 0]
          if attempts < 3 {
            performed[key] = attempts + 1
            perform(request)
            continue
          }
        }
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    throw SpikeProbeError.timedOut(lastState: lastState)
  }

  /// A real drag (finger held still before lifting, so no momentum) or a fling (lifted at speed).
  func perform(_ request: SpikeStatus.Request) {
    let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
    let from = origin.withOffset(CGVector(dx: request.x, dy: request.fromY))
    let to = origin.withOffset(CGVector(dx: request.x, dy: request.toY))
    switch request.kind {
    case "drag":
      let speed = abs(request.toY - request.fromY) / max(request.duration, 0.1)
      from.press(
        forDuration: 0.2, thenDragTo: to, withVelocity: XCUIGestureVelocity(rawValue: CGFloat(speed)),
        thenHoldForDuration: 0.5)
    default:
      from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
    }
  }

  /// Keeps the last status JSON with the test results.
  func attachStatus(to testCase: XCTestCase, name: String) {
    let attachment = XCTAttachment(string: lastJSON)
    attachment.name = name
    attachment.lifetime = .keepAlways
    testCase.add(attachment)
  }
}

enum SpikeEnvironment {
  static func value(_ key: String) -> String? {
    guard let value = ProcessInfo.processInfo.environment[key], !value.isEmpty else { return nil }
    return value
  }

  /// Seeds in `1-20` / `1,4,7` notation, in order.
  static func seedList(_ seeds: String) -> [UInt64] {
    seeds.split(separator: ",").flatMap { part -> [UInt64] in
      let bounds = part.split(separator: "-").compactMap { UInt64($0) }
      if bounds.count == 2 { return bounds[0] <= bounds[1] ? Array(bounds[0]...bounds[1]) : [] }
      return bounds
    }
  }

  /// Number of seeds in `1-20` / `1,4,7` notation.
  static func seedCount(_ seeds: String) -> Int {
    seedList(seeds).count
  }
}

/// Launch arguments, timeouts and messages shared by the probe UI tests.
enum ProbeRun {
  static let timeScale = SpikeEnvironment.value("TIMELINE_TIME_SCALE") ?? "1"

  /// Further attempts of an interaction inconclusive only because of a hitch or stall window
  /// (`TIMELINE_HITCH_RETRIES`; 0 by default and in `make gate-local`).
  static let hitchRetries = SpikeEnvironment.value("TIMELINE_HITCH_RETRIES") ?? "0"

  static func arguments(implementation: String, scenario: String, seeds: String) -> [String] {
    [
      "-TimelineImplementation", implementation, "-TimelineScenario", scenario, "-TimelineSeeds", seeds,
      "-TimelineTimeScale", timeScale, "-TimelineHitchRetries", hitchRetries,
    ]
  }

  static func timeout(seeds: String, perSeed: Double) -> TimeInterval {
    Double(SpikeEnvironment.seedCount(seeds)) * perSeed * max(Double(timeScale) ?? 1, 0.5) + 60
  }

  static func failures(_ seed: SpikeStatus.Seed) -> String {
    let lines =
      [seed.setupError].compactMap { $0 } + seed.phases.flatMap { $0.failures + $0.inconclusive }
    return lines.prefix(4).joined(separator: "; ")
  }

  /// Restores one seed's checkpoint in a fresh launch (a cold restore: the only seed of its launch) and
  /// returns that launch's status.
  @MainActor
  static func coldRestore(
    implementation: String, seed: UInt64, testCase: XCTestCase, extraArguments: [String] = []
  ) throws -> SpikeStatus {
    let driver = SpikeProbeDriver(
      arguments: arguments(implementation: implementation, scenario: "full", seeds: "\(seed)"))
    driver.launch(
      extraArguments: [
        "-TimelineRestore", "YES", "-TimelineReportName", "uitest-restore-\(implementation)-\(seed)",
      ] + extraArguments)
    defer {
      driver.attachStatus(to: testCase, name: "restore-\(implementation)-\(seed)-status.json")
      driver.app.terminate()
    }
    let restored = try driver.run(until: ["done"], timeout: timeout(seeds: "1", perSeed: 30))
    XCTAssertEqual(restored.seeds.map(\.seed), [seed], "restore launch of seed \(seed)")
    return restored
  }

  /// One line per seed: verdict, max deviation, inconclusive phases and repeated attempts.
  static func summary(_ status: SpikeStatus, label: String) -> String {
    let seeds = status.seeds.map { seed in
      "seed \(seed.seed) \(seed.passed ? "pass" : "FAIL") max \(String(format: "%.2f", seed.maxDeviation)) pt "
        + "inconclusive \(seed.inconclusiveCount)"
    }
    let order = status.observerOrder
    let counts = status.interactionCounts
    let stalls = status.postChangeStalls.map {
      "; fling stalls after a height change \($0.changeFollowedByStall)/\($0.changeSamples), after other samples "
        + "\($0.otherFollowedByStall)/\($0.otherSamples)"
    }
    return "\(label) [\(status.implementation) \(status.scenario)]: \(seeds.joined(separator: "; ")); "
      + "interactions \(counts.interactions), repeated attempts \(counts.repeated) (beyond 3 for hitch windows "
      + "\(counts.hitchRetries)), inconclusive after retries \(counts.inconclusive)\(stalls ?? ""); "
      + "observer order verified \(order.samplingAfterCommitVerified) during scroll \(order.verifiedDuringScroll), "
      + "out-of-cycle commits \(order.outOfCycleCommits), display frames without update "
      + "\(order.displayFramesWithoutUpdate); seconds per seed \(status.secondsPerSeed ?? 0)"
  }
}
