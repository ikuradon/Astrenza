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
  }

  struct Phase: Decodable {
    let stepIndex: Int
    let kind: String
    let status: String
    let skipped: String?
    let maxDeviation: Double?
    let sampleCount: Int?
    let travel: Double?
    let failures: [String]
    let excusedSamples: Int?
    let maxEnvelopeWidth: Double?
    let fault: Fault?
  }

  struct Seed: Decodable {
    let seed: UInt64
    let passed: Bool
    let setupError: String?
    let phases: [Phase]
    let restorePending: Bool
    let seconds: Double

    var maxDeviation: Double { phases.compactMap(\.maxDeviation).max() ?? 0 }
  }

  struct ObserverOrder: Decodable {
    let samplingAfterCommitVerified: Bool
  }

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
}

enum SpikeProbeError: Error {
  case timedOut(lastState: String)
}

/// Launches the spike harness, performs the real drags and flings it asks for, and returns its status.
@MainActor
final class SpikeProbeDriver {
  let app = XCUIApplication()
  private(set) var lastJSON = ""

  init(arguments: [String]) {
    var base = ["-TimelineSpike", "YES", "-TimelineInteractive", "YES"]
    // Simulator: the app also writes its full report files here (the app's data container may not
    // survive the test run).
    if let directory = SpikeEnvironment.value("PROBE_REPORT_DIR") {
      base += ["-TimelineReportCopyDirectory", directory]
    }
    app.launchArguments = base + arguments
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

  /// Number of seeds in `1-20` / `1,4,7` notation.
  static func seedCount(_ seeds: String) -> Int {
    seeds.split(separator: ",").reduce(0) { total, part in
      let bounds = part.split(separator: "-").compactMap { Int($0) }
      return total + (bounds.count == 2 ? max(bounds[1] - bounds[0] + 1, 0) : 1)
    }
  }
}
