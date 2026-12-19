import Foundation
import Testing

@testable import TimelineSpikeKit

/// The judges on real dumped traces: fling and restore phases recorded by the candidate gate on a CI
/// simulator and by the local gate (`Tests/Fixtures/RecordedTraces`), each with the verdict the judge gives it.
/// A change of the judge that changes one of these verdicts must be deliberate (update the expectation with the
/// reason).
///
/// Fling records without a judge input are rebuilt the way `ReportRejudgeTests` rebuilds them: the dumps do not
/// carry the commit before the touch-down, so the first-sample inconclusive that causes
/// (`mutationOverlaps(.firstSample)`) is left out of the verdict. A record with its judge input is judged as
/// the strict checker judges it.
struct RecordedTraceTests {
  struct Expectation: Sendable {
    let verdict: String
    let maxDeviation: Double
    /// `"<sample> <reason>"` of every failure, in order.
    let failures: [String]
    /// `"<sample> <reason>"` of every inconclusive reason other than the first-sample one, in order.
    let inconclusive: [String]
  }

  /// The verdicts the judge gives these traces (the same as the run reported: seed 7 fling attempt 1, seed 18
  /// fling attempt 2, seed 3 fling attempt 4, seed 7 cold restore, the local gate's seed 10 and seed 11 flings; its
  /// seed 15 fling is the exception, below).
  static let expectations: [String: Expectation] = [
    "fling passed": Expectation(verdict: "passed", maxDeviation: 0.9238968535845515, failures: [], inconclusive: []),
    // UIKit applied the release about 2 ms into the first deceleration frame: every row moved with the post and
    // the first step fell about 1 pt short of the steps after it, which the second step's reference is credited
    // with (`FlingReleaseTests`).
    "fling passed: release a few milliseconds into the first deceleration frame": Expectation(
      verdict: "passed", maxDeviation: 0.8984173192646949, failures: [], inconclusive: []),
    // The base of the onset jumps of `FlingReleaseTests`.
    "fling passed: clean onset": Expectation(
      verdict: "passed", maxDeviation: 0.5858635065432622, failures: [], inconclusive: []),
    // The base of the handoff jumps of `FlingReleaseTests`: the pin is handed over in the second deceleration step.
    "fling passed: onset handoff": Expectation(
      verdict: "passed", maxDeviation: 0.7811857547312115, failures: [], inconclusive: []),
    // An on-time stall three samples after growth of an off-screen row above the anchor was applied,
    // compensated, mid-deceleration (the mechanism the all-rows momentum hold removes). A touch was skipped
    // three frames before the lift (sample 32): the start of the deceleration is not judged, the stall is.
    "fling failed: on-time stall after compensated off-screen growth mid-deceleration": Expectation(
      verdict: "failed", maxDeviation: 3.964314657313139, failures: ["60 deviationExceeded(points: 3.964314657313139)"],
      inconclusive: [
        "159 unattributedHeightChange", "35 touchGapBeforeLift", "156 ambiguousStop",
        "159 mutationOverlaps(TimelineSpikeKit.MutationOverlap.windowExit)",
      ]),
    "fling inconclusive: hitch window": Expectation(
      verdict: "inconclusive", maxDeviation: 0.3762600138653056, failures: [],
      inconclusive: ["54 mutationOverlaps(TimelineSpikeKit.MutationOverlap.hitchWindow)"]),
    "cold relaunch restore passed": Expectation(
      verdict: "passed", maxDeviation: 5.820766091346741e-10, failures: [], inconclusive: []),
  ]

  @Test func recordedTracesKeepTheirVerdicts() throws {
    let traces = try RecordedTraces.load()
    #expect(Set(traces.map(\.name)) == Set(Self.expectations.keys))
    for trace in traces {
      let result = DeviationEvaluator().evaluate(seed: trace.seed, phase: trace.record)
      let judged = RecordedTraces.Judged(result, kind: trace.record.kind)
      print(
        "recorded trace \(trace.name): \(judged.verdict) \(judged.maxDeviation) failures \(judged.failures) "
          + "inconclusive \(judged.inconclusive)")
      guard let expected = Self.expectations[trace.name] else { continue }
      #expect(judged.verdict == expected.verdict, "\(trace.name)")
      #expect(abs(judged.maxDeviation - expected.maxDeviation) < 1e-6, "\(trace.name): \(judged.maxDeviation)")
      #expect(judged.failures == expected.failures, "\(trace.name)")
      #expect(judged.inconclusive == expected.inconclusive, "\(trace.name)")
    }
  }
}

/// The fixture file: phases of a dumped report with what the judge needs to rebuild their records.
enum RecordedTraces {
  struct Trace {
    let name: String
    let seed: UInt64
    let record: ProbePhaseRecord
  }

  struct Judged {
    let verdict: String
    let maxDeviation: Double
    let failures: [String]
    let inconclusive: [String]

    init(_ result: ProbePhaseResult, kind: ProbePhaseKind) {
      let open = result.inconclusive.filter { kind != .fling || $0.reason != .mutationOverlaps(.firstSample) }
      verdict = !result.failures.isEmpty ? "failed" : (open.isEmpty ? "passed" : "inconclusive")
      maxDeviation = result.maxDeviation
      failures = result.failures.map { "\($0.sampleIndex ?? -1) \($0.reason)" }
      inconclusive = open.map { "\($0.sampleIndex ?? -1) \($0.reason)" }
    }
  }

  private struct File: Decodable {
    let traces: [Entry]
  }

  private struct Entry: Decodable {
    let name: String
    let seed: UInt64
    /// The report's viewport: ruler, top, bottom.
    let viewport: [Double]
    let savedAnchorOffset: Double?
    let phase: DumpedPhase
  }

  static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/RecordedTraces")

  static func load() throws -> [Trace] {
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.flatMap { url in
      try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).traces.map(trace)
    }
  }

  private static func trace(_ entry: Entry) -> Trace {
    let phase = entry.phase
    let viewport = ProbeViewport(minY: entry.viewport[1], maxY: entry.viewport[2])
    let dumped = phase.samples ?? []
    if let input = phase.judgeInput {
      // Recorded under rule R6 with its judge input: rebuilt as the strict checker rebuilds it (`ReportRejudge`).
      return Trace(
        name: entry.name, seed: entry.seed,
        record: input.record(stepIndex: phase.stepIndex, kind: phase.kind, samples: dumped))
    }
    let samples = phase.kind.allowsRepick ? repinned(dumped, viewport: viewport) : dumped
    var record = ProbePhaseRecord(
      stepIndex: phase.stepIndex, kind: phase.kind, checksSecondaryAnchor: false,
      viewport: viewport,
      expectedFrames: phase.expectedFrames ?? samples.count, coveredFrames: phase.coveredFrames, samples: samples,
      gesture: phase.gesture, liftIndex: phase.liftIndex)
    record.savedAnchorOffset = entry.savedAnchorOffset
    return Trace(name: entry.name, seed: entry.seed, record: record)
  }

  /// The traces were recorded by the probe before anchor rule R6 (decision 0002), which pinned the first row
  /// whose top was at or below the ruler. The judge validates every handoff with the R6 successor, so the
  /// top anchors are pinned again on the dumped geometry as the R6 probe pins them (first sample, then the
  /// successor in the sample after the pinned row left the viewport; never on an out-of-cycle commit). A
  /// sample whose pinned row is unchanged keeps its dumped observation; the rows themselves are untouched.
  static func repinned(_ samples: [ProbeSample], viewport: ProbeViewport) -> [ProbeSample] {
    var pinned: TimelineRowID?
    var pinnedIDs: [TimelineRowID] = []
    var pending = false
    var result: [ProbeSample] = []
    for var sample in samples {
      if pinned == nil || (pending && !sample.outOfCycle) {
        pending = false
        if let next = AnchorHandoff.successor(in: sample, viewport: viewport), next != pinned {
          pinned = next
          pinnedIDs.append(next)
        }
      }
      if let pinned, sample.topAnchor?.rowID != pinned {
        let observed = sample.rows.filter { $0.rowID == pinned }
        sample.topAnchor = AnchorObservation(
          rowID: pinned, minY: observed.count == 1 ? observed[0].minY : nil, height: observed.first?.height ?? 0)
      }
      sample.anchorOrders = pinnedIDs.compactMap { id in sample.order(of: id).map { RowOrder(rowID: id, order: $0) } }
      if AnchorHandoff.allowsHandoff(after: sample.topAnchor, viewport: viewport) { pending = true }
      result.append(sample)
    }
    return result
  }
}
