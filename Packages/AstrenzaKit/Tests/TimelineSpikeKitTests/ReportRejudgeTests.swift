import Foundation
import Testing

@testable import TimelineSpikeKit

/// Offline re-judge of dumped probe reports (`-TimelineDumpSamples YES`): every fling attempt with samples
/// is judged again with the post-change rule (G1e) and without it, and every attempt whose verdict or
/// failures differ is listed with the sample, its deviation, whether it was late or a stall, and the
/// observed change before it (which rows changed height, visible or not).
///
/// Runs only when `TIMELINE_REJUDGE_REPORTS` names report files (separated by `:`), e.g.
/// `TIMELINE_REJUDGE_REPORTS=uitest-probe-collection.json swift test --filter ReportRejudgeTests`.
/// `TIMELINE_REJUDGE_OUTPUT` optionally names a JSON file for the full table.
///
/// A phase with its judge input (`judgeInput`, reports since the second G1e review) is judged with
/// exactly that input. Older reports do not carry the commit before the touch-down or the commits since a
/// batch before the phase, so their leading samples are judged without them: the verdicts here leave out
/// the resulting first-sample inconclusive (`mutationOverlaps(.firstSample)`), and each row also gives the
/// reported status, so a re-judge that differs from the run without the rule shows any other gap.
struct ReportRejudgeTests {
  static let reports = ProcessInfo.processInfo.environment["TIMELINE_REJUDGE_REPORTS"]

  @Test(.enabled(if: reports != nil)) func rejudgeDumpedReports() throws {
    let paths = (Self.reports ?? "").split(separator: ":").map(String.init)
    var rows: [RejudgedAttempt] = []
    for path in paths {
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      let report = try JSONDecoder().decode(DumpedReport.self, from: data)
      let viewport = report.viewport.map { ProbeViewport(minY: $0[1], maxY: $0[2]) } ?? TestList.viewport
      for seed in report.seeds {
        for phase in seed.phases where phase.kind == .fling {
          let attempts = (phase.attempts ?? []) + [phase]
          for (number, attempt) in attempts.enumerated() {
            guard
              let row = RejudgedAttempt(
                file: URL(fileURLWithPath: path).lastPathComponent, seed: seed.seed, attempt: number + 1,
                final: number == attempts.count - 1, phase: attempt, viewport: viewport)
            else { continue }
            rows.append(row)
          }
        }
      }
    }
    for row in rows { print(row.line) }
    let changed = rows.filter(\.changed)
    let weaker = rows.filter(\.weaker)
    print("rejudged \(rows.count) fling attempts, \(changed.count) changed, \(weaker.count) weaker with the rule")
    if let output = ProcessInfo.processInfo.environment["TIMELINE_REJUDGE_OUTPUT"] {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(rows).write(to: URL(fileURLWithPath: output))
    }
    #expect(!rows.isEmpty, "no fling attempt with samples in \(paths)")
    // The post-change rule never passes what the earlier rule failed.
    #expect(weaker.isEmpty, "\(weaker.map(\.line))")
  }
}

/// The parts of a dumped run report the re-judge needs.
struct DumpedReport: Decodable {
  let viewport: [Double]?
  let seeds: [DumpedSeed]
}

struct DumpedSeed: Decodable {
  let seed: UInt64
  let phases: [DumpedPhase]
}

struct DumpedPhase: Decodable {
  let stepIndex: Int
  let kind: ProbePhaseKind
  let status: String
  let maxDeviation: Double?
  let expectedFrames: Int?
  let coveredFrames: Int?
  let liftIndex: Int?
  let gesture: GestureRecord?
  let samples: [ProbeSample]?
  let judgeInput: ProbeJudgeInput?
  let attempts: [DumpedPhase]?
}

/// One fling attempt judged with and without the post-change rule.
struct RejudgedAttempt: Encodable {
  struct Verdict: Encodable {
    let verdict: String
    let maxDeviation: Double
    let failures: [String]
    let inconclusive: [String]
  }

  /// A sample whose judgement differs, with the change before it.
  struct Difference: Encodable {
    let sample: Int
    let failure: String
    let deviation: Double?
    let late: Bool
    let intervalMs: Double
    let medianIntervalMs: Double
    let stalled: Bool
    let excusedBefore: Bool
    let observedChange: Int?
    /// Rows whose presented height changed at `observedChange`: id, delta, visible in the viewport.
    let changedRows: [String]
    /// Rows tagged in the batches whose window covers the change, and whether they were on screen.
    let taggedRows: [String]
  }

  let file: String
  let seed: UInt64
  let step: Int
  let attempt: Int
  let final: Bool
  let reported: String
  let reportedMaxDeviation: Double?
  let withoutRule: Verdict
  let withRule: Verdict
  let postChangeSamples: [Int]
  let differences: [Difference]

  var changed: Bool { withoutRule.verdict != withRule.verdict || withoutRule.failures != withRule.failures }
  /// Passed with the rule where the earlier rule failed.
  var weaker: Bool { withRule.verdict == "passed" && withoutRule.verdict == "failed" }

  init?(file: String, seed: UInt64, attempt: Int, final: Bool, phase: DumpedPhase, viewport: ProbeViewport) {
    guard let samples = phase.samples, !samples.isEmpty else { return nil }
    let record =
      phase.judgeInput?.record(stepIndex: phase.stepIndex, kind: phase.kind, samples: samples)
      ?? ProbePhaseRecord(
        stepIndex: phase.stepIndex, kind: phase.kind, checksSecondaryAnchor: false, viewport: viewport,
        expectedFrames: phase.expectedFrames ?? samples.count, coveredFrames: phase.coveredFrames, samples: samples,
        gesture: phase.gesture, liftIndex: phase.liftIndex)
    var old = DeviationEvaluator()
    old.judgesPostChangeWindows = false
    let before = old.evaluate(seed: seed, phase: record)
    let after = DeviationEvaluator().evaluate(seed: seed, phase: record)
    self.file = file
    self.seed = seed
    step = phase.stepIndex
    self.attempt = attempt
    self.final = final
    reported = phase.status
    reportedMaxDeviation = phase.maxDeviation
    withoutRule = Self.verdict(before)
    withRule = Self.verdict(after)
    postChangeSamples = after.postChangeSamples
    let oldFailures = Set(before.failures.map { "\($0.sampleIndex ?? -1) \($0.reason)" })
    let oldInconclusive = Set(before.inconclusive.map { "\($0.sampleIndex ?? -1) \($0.reason)" })
    let fresh = (after.failures + after.inconclusive).filter { failure in
      let key = "\(failure.sampleIndex ?? -1) \(failure.reason)"
      return !oldFailures.contains(key) && !oldInconclusive.contains(key)
    }
    differences = fresh.compactMap { failure in
      guard let index = failure.sampleIndex else { return nil }
      return Self.difference(
        index: index, failure: failure, record: record, before: before, after: after)
    }
  }

  var line: String {
    let mark = changed ? "CHANGED" : "same"
    var text =
      "\(file) seed \(seed) step \(step) attempt \(attempt)\(final ? " (final)" : "") reported \(reported) "
      + String(format: "%.3f", reportedMaxDeviation ?? 0) + " | without rule \(withoutRule.verdict) "
      + String(format: "%.3f", withoutRule.maxDeviation) + " | with rule \(withRule.verdict) "
      + String(format: "%.3f", withRule.maxDeviation) + " | \(mark)"
    for difference in differences {
      text +=
        "\n    sample \(difference.sample): \(difference.failure)"
        + (difference.deviation.map { String(format: " dev %.3f pt", $0) } ?? "")
        + String(format: " interval %.1f ms (median %.1f)", difference.intervalMs, difference.medianIntervalMs)
        + (difference.late ? " LATE" : "") + (difference.stalled ? " STALL" : "")
        + (difference.excusedBefore ? " excused-before" : "")
        + " change at \(difference.observedChange.map(String.init) ?? "-"): \(difference.changedRows)"
        + " tagged \(difference.taggedRows)"
    }
    return text
  }

  /// The verdict without the first-sample inconclusive the missing pre-touch commit causes (the post-change
  /// rule does not touch the finger-locked samples).
  private static func verdict(_ result: ProbePhaseResult) -> Verdict {
    let open = result.inconclusive.filter { $0.reason != .mutationOverlaps(.firstSample) }
    let verdict = !result.failures.isEmpty ? "failed" : (open.isEmpty ? "passed" : "inconclusive")
    return Verdict(
      verdict: verdict, maxDeviation: result.maxDeviation, failures: result.failures.map(\.description),
      inconclusive: result.inconclusive.map(\.description))
  }

  private static func difference(
    index: Int, failure: ProbeFailure, record: ProbePhaseRecord, before: ProbePhaseResult, after: ProbePhaseResult
  ) -> Difference {
    let viewport = record.viewport
    let samples = record.samples
    let lift = record.liftIndex ?? 0
    let median = FlingJudge.medianInterval(timestamps: samples[lift...].map(\.timestamp)) * 1_000
    let interval = index > 0 ? (samples[index].timestamp - samples[index - 1].timestamp) * 1_000 : 0
    let change = after.observedChanges.filter { $0 < index }.max()
    var changedRows: [String] = []
    var taggedRows: [String] = []
    if let change, change > 0 {
      let now = samples[change]
      let previous = samples[change - 1]
      for row in now.rows {
        guard let old = previous.uniqueRow(row.rowID), abs(old.height - row.height) > MutationWindows.heightTolerance
        else { continue }
        let visible = viewport.isVisible(minY: row.minY, height: row.height)
        changedRows.append(
          "\(row.rowID.rawValue) \(String(format: "%+.2f", row.height - old.height)) "
            + (visible && row.visible ? "visible" : "off-viewport"))
      }
      for tag in max(0, change - MutationWindows.trailingSamples)...change where samples[tag].isTaggedChange {
        for id in samples[tag].changedRows {
          let row = samples[tag].rows.first { $0.rowID == id }
          let place = row.map { $0.visible ? "visible" : "near" } ?? "off-screen"
          taggedRows.append("\(id.rawValue)@\(tag) \(place)")
        }
      }
    }
    var deviation: Double?
    if case .deviationExceeded(let points) = failure.reason { deviation = points }
    return Difference(
      sample: index, failure: "\(failure.reason)", deviation: deviation,
      late: interval > FlingJudge.lateFactor * median, intervalMs: interval, medianIntervalMs: median,
      stalled: after.stalledSamples.contains(index), excusedBefore: before.excusedSamples.contains(index),
      observedChange: change, changedRows: changedRows, taggedRows: taggedRows)
  }
}
