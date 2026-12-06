import Foundation
import TimelineSpikeKit

/// What the harness is doing. UI tests poll this through the status accessibility element.
enum SpikeRunState: String, Codable, Sendable {
  case starting
  case running
  /// Waiting for a real drag; `SpikeRunReport.request` says where.
  case awaitingDrag
  /// Waiting for a real fling; `SpikeRunReport.request` says where.
  case awaitingFling
  /// Checkpoints were saved; terminate and relaunch with `-TimelineRestore YES` to measure the restore.
  case awaitingRelaunch
  /// Smoothness soak: resolves, inserts and gap loads keep running while the test scrolls.
  case soaking
  case done
}

/// A real interaction the harness needs from XCUITest, in window points.
struct SpikeInteractionRequest: Codable, Sendable, Equatable {
  enum Kind: String, Codable, Sendable {
    case drag
    case fling
  }

  let kind: Kind
  let x: Double
  let fromY: Double
  let toY: Double
  /// Drag: seconds the finger takes from `fromY` to `toY`, then it holds still before lifting.
  let duration: Double
}

/// Fault injection for the probe's live sensitivity proof.
struct SpikeFault: Codable, Sendable, Equatable {
  enum Kind: String, Codable, Sendable {
    /// Shift the list container for exactly one Core Animation commit.
    case transient
    /// Shift the list container for the rest of the seed.
    case permanent
  }

  /// Where the fault is injected.
  enum Phase: String, Codable, Sendable {
    /// Halfway through the first idle phase of each seed.
    case idle
    /// Mid-deceleration of the first real fling of each seed (needs XCUITest).
    case fling
  }

  let kind: Kind
  let points: Double
  let phase: Phase

  /// Parses `transient:2`, `permanent:1.5` or with a phase, `transient:2@fling` (default `idle`).
  init?(argument: String) {
    let target = argument.split(separator: "@")
    let parts = target[0].split(separator: ":")
    guard parts.count == 2, target.count <= 2, let kind = Kind(rawValue: String(parts[0])),
      let points = Double(parts[1]), let phase = Phase(rawValue: target.count == 2 ? String(target[1]) : "idle")
    else { return nil }
    self.kind = kind
    self.points = points
    self.phase = phase
  }
}

/// A fault injected in a phase, and whether the judge flagged it.
struct SpikePhaseFault: Codable, Sendable {
  /// First sample that saw the shift.
  let sampleIndex: Int
  /// Fling: the sample fell in a hitch window (judged against the envelope).
  let inHitchWindow: Bool
  /// First failing sample at or after `sampleIndex`; `nil` when the fault was not flagged.
  let detectedAtSample: Int?
}

enum SpikePhaseStatus: String, Codable, Sendable {
  case passed
  case failed
  /// Not measured in this run; `SpikePhaseReport.skipped` says why.
  case skipped
}

struct SpikePhaseReport: Codable, Sendable {
  let stepIndex: Int
  let kind: ProbePhaseKind
  /// Not measured in this run (for example a real drag without XCUITest), with the reason.
  var skipped: String?
  var status = SpikePhaseStatus.failed
  var maxDeviation: Double?
  var sampleCount: Int?
  var coveredFrames: Int?
  var expectedFrames: Int?
  /// Sum of |frame-to-frame movement| of the top anchor, points (shows that scroll phases scrolled).
  var travel: Double?
  var seconds: Double?
  var failures: [String] = []
  /// Fling: samples excused in hitch windows (judged against the envelope), and the widest envelope.
  var excusedSamples: Int?
  var maxEnvelopeWidth: Double?
  /// Fault injected in this phase, if any.
  var fault: SpikePhaseFault?
  var diagnostics: ProbePhaseDiagnostics?
  /// Raw samples, only with `-TimelineDumpSamples YES`.
  var samples: [ProbeSample]?
}

struct SpikeSeedReport: Codable, Sendable {
  let seed: UInt64
  var passed = false
  var setupError: String?
  var phases: [SpikePhaseReport] = []
  /// A relaunch checkpoint was saved; the restore is measured in the next launch.
  var restorePending = false
  /// Restore launch: this seed was restored right after a cold launch (the first one in the launch).
  var coldLaunch = false
  var seconds = 0.0

  var maxDeviation: Double { phases.compactMap(\.maxDeviation).max() ?? 0 }
}

struct SpikeRunReport: Codable, Sendable {
  var implementation: String
  var scenario: String
  var mode: String
  var timeScale: Double
  var interactive: Bool
  var fault: SpikeFault?
  var plannedSeeds: [UInt64]
  var state = SpikeRunState.starting
  var request: SpikeInteractionRequest?
  var currentSeed: UInt64?
  var currentStep: Int?
  var seeds: [SpikeSeedReport] = []
  var observerOrder = ObserverOrderReport()
  /// Hitch estimate over scripted scrolling (scenario) or real scrolling (soak).
  var hitchMillisecondsPerSecond = 0.0
  var hitchMeasuredSeconds = 0.0
  var viewport: [Double]?
  var notes: [String] = []

  var passed: Bool { !seeds.isEmpty && seeds.allSatisfy(\.passed) }
  var secondsPerSeed: Double? {
    let finished = seeds.filter { $0.seconds > 0 }
    return finished.isEmpty ? nil : finished.map(\.seconds).reduce(0, +) / Double(finished.count)
  }

  private enum CodingKeys: String, CodingKey {
    case implementation, scenario, mode, timeScale, interactive, fault, plannedSeeds, state, request, currentSeed
    case currentStep, seeds, observerOrder, hitchMillisecondsPerSecond, hitchMeasuredSeconds, viewport, notes
    case passed, secondsPerSeed
  }

  init(
    implementation: String, scenario: String, mode: String, timeScale: Double, interactive: Bool, fault: SpikeFault?,
    plannedSeeds: [UInt64]
  ) {
    self.implementation = implementation
    self.scenario = scenario
    self.mode = mode
    self.timeScale = timeScale
    self.interactive = interactive
    self.fault = fault
    self.plannedSeeds = plannedSeeds
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    implementation = try container.decode(String.self, forKey: .implementation)
    scenario = try container.decode(String.self, forKey: .scenario)
    mode = try container.decode(String.self, forKey: .mode)
    timeScale = try container.decode(Double.self, forKey: .timeScale)
    interactive = try container.decode(Bool.self, forKey: .interactive)
    fault = try container.decodeIfPresent(SpikeFault.self, forKey: .fault)
    plannedSeeds = try container.decode([UInt64].self, forKey: .plannedSeeds)
    state = try container.decode(SpikeRunState.self, forKey: .state)
    request = try container.decodeIfPresent(SpikeInteractionRequest.self, forKey: .request)
    currentSeed = try container.decodeIfPresent(UInt64.self, forKey: .currentSeed)
    currentStep = try container.decodeIfPresent(Int.self, forKey: .currentStep)
    seeds = try container.decode([SpikeSeedReport].self, forKey: .seeds)
    observerOrder = try container.decode(ObserverOrderReport.self, forKey: .observerOrder)
    hitchMillisecondsPerSecond = try container.decode(Double.self, forKey: .hitchMillisecondsPerSecond)
    hitchMeasuredSeconds = try container.decode(Double.self, forKey: .hitchMeasuredSeconds)
    viewport = try container.decodeIfPresent([Double].self, forKey: .viewport)
    notes = try container.decode([String].self, forKey: .notes)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(implementation, forKey: .implementation)
    try container.encode(scenario, forKey: .scenario)
    try container.encode(mode, forKey: .mode)
    try container.encode(timeScale, forKey: .timeScale)
    try container.encode(interactive, forKey: .interactive)
    try container.encodeIfPresent(fault, forKey: .fault)
    try container.encode(plannedSeeds, forKey: .plannedSeeds)
    try container.encode(state, forKey: .state)
    try container.encodeIfPresent(request, forKey: .request)
    try container.encodeIfPresent(currentSeed, forKey: .currentSeed)
    try container.encodeIfPresent(currentStep, forKey: .currentStep)
    try container.encode(seeds, forKey: .seeds)
    try container.encode(observerOrder, forKey: .observerOrder)
    try container.encode(hitchMillisecondsPerSecond, forKey: .hitchMillisecondsPerSecond)
    try container.encode(hitchMeasuredSeconds, forKey: .hitchMeasuredSeconds)
    try container.encodeIfPresent(viewport, forKey: .viewport)
    try container.encode(notes, forKey: .notes)
    try container.encode(passed, forKey: .passed)
    try container.encodeIfPresent(secondsPerSeed, forKey: .secondsPerSeed)
  }

  /// The report without samples, diagnostics and long failure lists, for the accessibility element.
  var compact: SpikeRunReport {
    var copy = self
    copy.seeds = seeds.map { seed in
      var seed = seed
      seed.phases = seed.phases.map { phase in
        var phase = phase
        phase.samples = nil
        phase.diagnostics = nil
        phase.failures = Array(phase.failures.prefix(2))
        return phase
      }
      return seed
    }
    return copy
  }

  func json(pretty: Bool = false) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
    encoder.nonConformingFloatEncodingStrategy = .convertToString(
      positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
    guard let data = try? encoder.encode(self) else { return "{}" }
    return String(bytes: data, encoding: .utf8) ?? "{}"
  }
}

/// A structural change replayed after relaunch, so the saved anchor row exists again.
struct SpikeMutationRecord: Codable, Sendable, Equatable {
  enum Kind: String, Codable, Sendable {
    case insertAtTop
    case loadGap
  }

  let kind: Kind
  let count: Int
}

/// What the probe saw at a relaunch checkpoint (ground truth for the restore check), saved per
/// implementation and seed.
struct SpikeCheckpoint: Codable, Sendable {
  let implementation: String
  let seed: UInt64
  let rowID: TimelineRowID
  /// Row top minus the ruler, from presentation geometry.
  let offset: Double
  /// Viewport at the checkpoint: ruler, minY, maxY in window coordinates.
  let viewport: [Double]
  let mutations: [SpikeMutationRecord]
  /// Whether the implementation had reported a reading anchor to persist.
  let readingAnchorReported: Bool

  private static func key(implementation: String, seed: UInt64) -> String {
    "timelineSpike.checkpoint.\(implementation).\(seed)"
  }

  func save(to defaults: UserDefaults = .standard) {
    guard let data = try? JSONEncoder().encode(self) else { return }
    defaults.set(data, forKey: Self.key(implementation: implementation, seed: seed))
  }

  static func load(implementation: String, seed: UInt64, from defaults: UserDefaults = .standard) -> SpikeCheckpoint? {
    guard let data = defaults.data(forKey: key(implementation: implementation, seed: seed)) else { return nil }
    return try? JSONDecoder().decode(SpikeCheckpoint.self, from: data)
  }

  static func remove(implementation: String, seed: UInt64, from defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: key(implementation: implementation, seed: seed))
  }
}

/// Writes reports to the app's Documents directory, and to `copyDirectory` when given. Never logs
/// either location.
enum SpikeReportWriter {
  static func write(_ text: String, name: String, copyDirectory: String? = nil) {
    var directories = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).prefix(1).map { $0 }
    if let copyDirectory { directories.append(URL(fileURLWithPath: copyDirectory, isDirectory: true)) }
    let data = Data(text.utf8)
    for directory in directories {
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try? data.write(to: directory.appendingPathComponent("\(name).json"), options: .atomic)
    }
  }
}
