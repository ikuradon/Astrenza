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
  /// 1 for the first request of a step; repeated interactions (not delivered, or inconclusive) count up.
  var attempt = 1
}

enum SpikePhaseStatus: String, Codable, Sendable {
  case passed
  case failed
  /// Could not be judged (`SpikePhaseReport.inconclusive` says why). Never a pass.
  case inconclusive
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
  /// Why the phase could not be judged (status `inconclusive`).
  var inconclusive: [String] = []
  /// Fling: samples excused in hitch windows (judged against the envelope), and the widest envelope.
  var excusedSamples: Int?
  /// Fling: stalls (each opens a hitch window like a late frame).
  var stalledSamples: Int?
  var maxEnvelopeWidth: Double?
  /// Anchor handoffs judged through a bridge row.
  var handoffs: Int?
  /// Fling: first sample after the lift, and the decay factor per millisecond it was judged with.
  var liftIndex: Int?
  var decayPerMillisecond: Double?
  /// Fault injected in this phase, if any.
  var fault: SpikePhaseFault?
  /// Drag and fling: the gesture reached the list (its pan gesture recognizer began).
  var delivered = false
  var gesture: GestureRecord?
  /// What the phase had to exercise (mutations applied and observed), and whether it did.
  var requirements: [SpikeRequirement] = []
  /// Fling: stalls right after samples that presented a height change, against the other samples.
  var postChangeStalls: PostChangeStalls?
  /// The top anchor at the phase's (attempt's) first sample.
  var startAnchor: AnchorObservation?
  /// Interactions: injected growth that never found a sample where it could be judged (dropped).
  var droppedInjections: Int?
  /// Earlier attempts of a repeated interaction (not delivered or inconclusive), oldest first.
  var attempts: [SpikePhaseReport] = []
  /// Interactions: inconclusive only because of a hitch or stall window, with the evidence (late
  /// intervals above 1.5x the median, stalls); such an attempt may be repeated beyond the usual attempts.
  var hitchWindowInconclusive = false
  var hitchEvidence: String?
  /// Interactions: attempts made beyond the usual ones for hitch-window inconclusives.
  var hitchRetries: Int?
  var diagnostics: ProbePhaseDiagnostics?
  /// Fling: what the list's momentum hold did in this phase (attempt).
  var hold: SpikeHoldEvidence?
  /// Raw samples, only with `-TimelineDumpSamples YES`.
  var samples: [ProbeSample]?
  /// With the samples: everything else the evaluator judged the phase with (gesture, lift, the commit
  /// before the touch-down, commits since a change before the start, viewport), so the report can be
  /// judged again from the report alone (`ReportRejudge`, the strict candidate checker).
  var judgeInput: ProbeJudgeInput?
}

/// A required mutation or condition of a phase.
struct SpikeRequirement: Codable, Sendable {
  let name: String
  var met: Bool
}

/// A mutation the scenario asked for (seeded script), with the row it resolved to at run time.
struct SpikeRequestedMutation: Codable, Sendable {
  let step: Int
  /// Seconds after the phase start (drag and fling: touch-down; others: first sample).
  let offset: Double
  let kind: String
  let rowID: String?
  let points: Double?
  /// Id of the tagged request (`TimelineApplyBatch.requestIDs`); `nil` for Dynamic Type.
  var request: Int?
  /// Late changes: the phase's sample count when the change was queued, the index of the first sample that can
  /// present it (the strict checker bounds "applied at once" by it).
  var sample: Int?
}

/// One applied batch that changed layout or scrolled (the workload actually run).
struct SpikeAppliedMutation: Codable, Sendable {
  /// Batch sequence number in the seed.
  let batch: Int
  /// UI update the batch was applied in (probe update index) and the step and sample it landed on.
  let frame: Int
  let step: Int?
  let sample: Int?
  let inserted: [String]
  let removed: [String]
  /// Row id to points (`nil` = expand, amount not known up front).
  let heightChanges: [String: Double?]
  let scroll: Double
  /// Ids of the tagged mutation requests this batch applied.
  var requests: [Int] = []
}

struct SpikeSeedReport: Codable, Sendable {
  let seed: UInt64
  var passed = false
  var setupError: String?
  /// Phase kinds of the steps this seed runs, in order (the full inventory unless phases are filtered).
  var plannedPhases: [ProbePhaseKind] = []
  var phases: [SpikePhaseReport] = []
  /// A relaunch checkpoint was saved; the restore is measured in the next launch.
  var restorePending = false
  /// Restore launch: this seed was restored right after a cold launch (the only seed of its launch).
  var coldLaunch = false
  /// The relaunch checkpoint: saved (scenario launch) or restored (restore launch). The strict checker
  /// matches the two and re-judges the restore samples against it.
  var checkpoint: SpikeCheckpointSummary?
  var seconds = 0.0
  /// The seeded mutation script as resolved at run time, and every applied batch (F12 workload log).
  var requestedMutations: [SpikeRequestedMutation] = []
  var appliedMutations: [SpikeAppliedMutation] = []
  #if DEBUG
    /// Home replay (the real-data mode of the local gate): what the seed's trace brought on screen.
    var home: HomeReplaySeedWorkload?
  #endif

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
  /// `-TimelinePhases`: only steps of these kinds run (never a candidate run).
  var phaseFilter: [ProbePhaseKind]?
  var state = SpikeRunState.starting
  var request: SpikeInteractionRequest?
  var currentSeed: UInt64?
  var currentStep: Int?
  var seeds: [SpikeSeedReport] = []
  var observerOrder = ObserverOrderReport()
  /// Hitch estimate over scripted scrolling (scenario) or real scrolling (soak).
  var hitchMillisecondsPerSecond = 0.0
  var hitchMeasuredSeconds = 0.0
  /// Soak: every layout mutation applied, and those applied while the list was scrolling (the workload
  /// behind the hitch number).
  var soakMutations: [String: Int] = [:]
  var soakMutationsWhileScrolling: [String: Int] = [:]
  var viewport: [Double]?
  var notes: [String] = []

  var passed: Bool { !seeds.isEmpty && seeds.allSatisfy(\.passed) }

  /// Post-change stalls over every fling of the run, repeated attempts included.
  var postChangeStalls: PostChangeStalls {
    var total = PostChangeStalls()
    for phase in seeds.flatMap(\.phases) {
      for attempt in phase.attempts + [phase] {
        if let stalls = attempt.postChangeStalls { total.add(stalls) }
      }
    }
    return total
  }
  var secondsPerSeed: Double? {
    let finished = seeds.filter { $0.seconds > 0 }
    return finished.isEmpty ? nil : finished.map(\.seconds).reduce(0, +) / Double(finished.count)
  }

  private enum CodingKeys: String, CodingKey {
    case implementation, scenario, mode, timeScale, interactive, fault, plannedSeeds, phaseFilter, state, request
    case currentSeed
    case currentStep, seeds, observerOrder, hitchMillisecondsPerSecond, hitchMeasuredSeconds
    case soakMutations, soakMutationsWhileScrolling, viewport, notes, passed, secondsPerSeed, postChangeStalls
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
    phaseFilter = try container.decodeIfPresent([ProbePhaseKind].self, forKey: .phaseFilter)
    state = try container.decode(SpikeRunState.self, forKey: .state)
    request = try container.decodeIfPresent(SpikeInteractionRequest.self, forKey: .request)
    currentSeed = try container.decodeIfPresent(UInt64.self, forKey: .currentSeed)
    currentStep = try container.decodeIfPresent(Int.self, forKey: .currentStep)
    seeds = try container.decode([SpikeSeedReport].self, forKey: .seeds)
    observerOrder = try container.decode(ObserverOrderReport.self, forKey: .observerOrder)
    hitchMillisecondsPerSecond = try container.decode(Double.self, forKey: .hitchMillisecondsPerSecond)
    hitchMeasuredSeconds = try container.decode(Double.self, forKey: .hitchMeasuredSeconds)
    soakMutations = try container.decodeIfPresent([String: Int].self, forKey: .soakMutations) ?? [:]
    soakMutationsWhileScrolling =
      try container.decodeIfPresent([String: Int].self, forKey: .soakMutationsWhileScrolling) ?? [:]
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
    try container.encodeIfPresent(phaseFilter, forKey: .phaseFilter)
    try container.encode(state, forKey: .state)
    try container.encodeIfPresent(request, forKey: .request)
    try container.encodeIfPresent(currentSeed, forKey: .currentSeed)
    try container.encodeIfPresent(currentStep, forKey: .currentStep)
    try container.encode(seeds, forKey: .seeds)
    try container.encode(observerOrder, forKey: .observerOrder)
    try container.encode(hitchMillisecondsPerSecond, forKey: .hitchMillisecondsPerSecond)
    try container.encode(hitchMeasuredSeconds, forKey: .hitchMeasuredSeconds)
    try container.encode(soakMutations, forKey: .soakMutations)
    try container.encode(soakMutationsWhileScrolling, forKey: .soakMutationsWhileScrolling)
    try container.encodeIfPresent(viewport, forKey: .viewport)
    try container.encode(notes, forKey: .notes)
    try container.encode(passed, forKey: .passed)
    try container.encodeIfPresent(secondsPerSeed, forKey: .secondsPerSeed)
    try container.encode(postChangeStalls, forKey: .postChangeStalls)
  }

  /// The report without samples, diagnostics and long failure lists, for the accessibility element.
  var compact: SpikeRunReport {
    var copy = self
    copy.seeds = seeds.map { seed in
      var seed = seed
      seed.requestedMutations = []
      seed.appliedMutations = []
      seed.phases = seed.phases.map { $0.compact }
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

extension SpikePhaseReport {
  /// Without samples, diagnostics and long lists, for the accessibility element.
  var compact: SpikePhaseReport {
    var phase = self
    phase.samples = nil
    phase.judgeInput = nil
    phase.diagnostics = nil
    phase.gesture = nil
    phase.failures = Array(failures.prefix(2))
    phase.inconclusive = Array(inconclusive.prefix(2))
    phase.attempts = attempts.map { attempt in
      var copy = attempt.compact
      copy.attempts = []
      return copy
    }
    return phase
  }
}

/// A structural change replayed after relaunch, so the saved anchor row exists again.
struct SpikeMutationRecord: Codable, Sendable, Equatable {
  enum Kind: String, Codable, Sendable {
    case insertAtTop
    case loadGap
    /// A late insert of `count` rows below `rowID` (rule R11).
    case insertLate
    /// A late removal of `rowID` (rule R11).
    case removeLate
  }

  let kind: Kind
  let count: Int
  /// The row of a late insert or removal.
  var rowID: String?
}

/// The part of a relaunch checkpoint a report carries: the saved row, its offset from the ruler, and the
/// ruler, in window coordinates.
struct SpikeCheckpointSummary: Codable, Sendable {
  let rowID: TimelineRowID
  let offset: Double
  let rulerY: Double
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

  var summary: SpikeCheckpointSummary {
    SpikeCheckpointSummary(rowID: rowID, offset: offset, rulerY: viewport.first ?? 0)
  }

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
