import Foundation
import Testing

@testable import TimelineSpikeKit

/// `ReportRejudge` (the `spike-rejudge` command the strict candidate checker runs) on a drag and a fling
/// built like real ones (`TestGesture`), and the fixture the checker's tests use
/// (`scripts/tests/fixtures/rejudge-interactions.json`): the same drag and fling with their judge input.
/// `TIMELINE_WRITE_REJUDGE_FIXTURE=1 swift test --filter ReportRejudgeFixtureTests` rewrites the fixture.
struct ReportRejudgeFixtureTests {
  /// One dumped phase as the harness writes it (the fields `ReportRejudge` reads).
  struct DumpedInteraction: Codable, Equatable {
    var stepIndex: Int
    var kind: ProbePhaseKind
    var sampleCount: Int
    var expectedFrames: Int
    var coveredFrames: Int
    var liftIndex: Int?
    var gesture: GestureRecord?
    var samples: [ProbeSample]
    var judgeInput: ProbeJudgeInput
    /// Earlier attempts of a repeated interaction, oldest first.
    var attempts: [DumpedInteraction]?
  }

  struct Fixture: Codable, Equatable {
    var drag: DumpedInteraction
    var fling: DumpedInteraction
    /// The drag with a late UIKit pan begin (7 frames, `LatePanBegin`): inconclusive.
    var lateDrag: DumpedInteraction
    /// The drag with its pan begun 120 frames (2 s) late: above `LatePanBegin.maximumDelayFrames`, a failure.
    var lateDragLong: DumpedInteraction
    /// A fling whose pan begins 18 frames into 20 moving frames (one more finger-down sample, then the lift):
    /// a failure.
    var lateFlingShort: DumpedInteraction
    /// The drag with a batch that grows the pinned row while R6 names the row below it, compensated against
    /// that row, which the probe pins from the batch's sample on (`AnchorHandoffAtBatchTests`): passing.
    var batchDrag: DumpedInteraction
  }

  static let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../../scripts/tests/fixtures/rejudge-interactions.json").standardized

  /// The scenario's drag (step 6) and fling (step 7): rows of 150 pt; the fling carries a compensated
  /// +2 pt growth of the row above its anchor mid-deceleration (tagged three samples before it presents)
  /// and a tagged batch on its last sample (the hold's release after the list stopped), both passing; and the
  /// drag with its pan begun 7 frames late (`LatePanBegin`), inconclusive.
  static func fixture() -> Fixture {
    let heights = Array(repeating: 150.0, count: 80)
    let drag = TestGesture(lift: false, heights: heights).build()
    var fling = TestGesture(heights: heights).build()
    let clean = TestList.samples(fling.frames, scroll: true)
    let grown = (clean[43].topAnchor.map { TestList.order(of: $0.rowID) } ?? 0) - 1
    fling.frames[40].changed = [grown]
    for index in 43..<fling.frames.count {
      fling.frames[index].heights[grown] += 2
      fling.frames[index].shift -= 2
    }
    fling.frames[fling.frames.count - 1].changed = [grown]
    let late = TestGesture(lift: false, heights: heights, panDelayFrames: 7).build()
    let long = TestGesture(movingFrames: 140, lift: false, heights: heights, panDelayFrames: 120).build()
    let short = TestGesture(movingFrames: 20, heights: heights, panDelayFrames: 18).build()
    var batchDrag = drag.frames
    if let batch = AnchorHandoffAtBatchTests.batchSample(in: TestList.samples(drag.frames, scroll: true), from: 12) {
      batchDrag = AnchorHandoffAtBatchTests.applyBatch(
        to: drag.frames, at: batch.index, pinned: batch.pinned, reference: .topAnchor)
    }
    return Fixture(
      drag: dumped(TestList.record(.drag, TestList.samples(drag.frames, scroll: true), gesture: drag.gesture), step: 6),
      fling: dumped(
        TestList.record(
          .fling, TestList.samples(fling.frames, scroll: true), gesture: fling.gesture, liftIndex: fling.liftIndex),
        step: 7),
      lateDrag: dumped(
        TestList.record(.drag, TestList.samples(late.frames, scroll: true), gesture: late.gesture), step: 6),
      lateDragLong: dumped(
        TestList.record(.drag, TestList.samples(long.frames, scroll: true), gesture: long.gesture), step: 6),
      lateFlingShort: dumped(
        TestList.record(
          .fling, TestList.samples(short.frames, scroll: true), gesture: short.gesture, liftIndex: short.liftIndex),
        step: 7),
      batchDrag: dumped(
        TestList.record(.drag, TestList.samples(batchDrag, scroll: true), gesture: drag.gesture), step: 6))
  }

  static func dumped(_ record: ProbePhaseRecord, step: Int) -> DumpedInteraction {
    DumpedInteraction(
      stepIndex: step, kind: record.kind, sampleCount: record.samples.count, expectedFrames: record.expectedFrames,
      coveredFrames: record.samples.count, liftIndex: record.liftIndex, gesture: record.gesture,
      samples: record.samples,
      judgeInput: {
        var input = ProbeJudgeInput(record)
        input.coveredFrames = record.samples.count
        return input
      }())
  }

  /// A report with one seed holding `phases`.
  static func report(_ phases: [DumpedInteraction]) throws -> Data {
    struct Seed: Encodable {
      let seed: UInt64
      let phases: [DumpedInteraction]
    }
    struct Report: Encodable {
      let seeds: [Seed]
    }
    return try JSONEncoder().encode(Report(seeds: [Seed(seed: 1, phases: phases)]))
  }

  @Test func fixtureIsCurrent() throws {
    let fixture = Self.fixture()
    if ProcessInfo.processInfo.environment["TIMELINE_WRITE_REJUDGE_FIXTURE"] == "1" {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      try encoder.encode(fixture).write(to: Self.fixtureURL)
    }
    let stored = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: Self.fixtureURL))
    #expect(stored == fixture, "rewrite with TIMELINE_WRITE_REJUDGE_FIXTURE=1")
  }

  @Test func judgeInputRebuildsTheRecord() throws {
    let built = TestGesture().build()
    var record = TestList.record(
      .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex,
      decay: 0.998)
    record.commitsSinceChangeBeforeStart = 2
    record.lastBatchFrameBeforeStart = (record.preTouchSample?.frame ?? 0) - 3
    let input = try JSONDecoder().decode(ProbeJudgeInput.self, from: JSONEncoder().encode(ProbeJudgeInput(record)))
    #expect(input.record(stepIndex: record.stepIndex, kind: record.kind, samples: record.samples) == record)
  }

  @Test func fixtureInteractionsPass() throws {
    let fixture = Self.fixture()
    let verdicts = try ReportRejudge.rejudge(Self.report([fixture.drag, fixture.fling, fixture.batchDrag]))
    #expect(verdicts.map(\.verdict) == ["passed", "passed", "passed"], "\(verdicts)")
    #expect(verdicts.map(\.step) == [6, 7, 6])
  }

  /// The batch drag hands the anchor over at its batch, to the row R6 named before it.
  @Test func theBatchDragHandsOverAtItsBatch() throws {
    let samples = Self.fixture().batchDrag.samples
    let index = try #require(samples.firstIndex { !$0.changedRows.isEmpty })
    let pinned = try #require(samples[index - 1].topAnchor?.rowID)
    #expect(samples[index].changedRows.contains(pinned))
    #expect(samples[index].topAnchor?.rowID != pinned)
    #expect(
      samples[index].topAnchor?.rowID == AnchorHandoff.successor(in: samples[index - 1], viewport: TestList.viewport))
  }

  /// Earlier attempts are judged too, after their phase: the late pan begin is inconclusive with its delay.
  @Test func earlierAttemptsAreJudged() throws {
    var fixture = Self.fixture()
    fixture.drag.attempts = [fixture.lateDrag]
    let verdicts = try ReportRejudge.rejudge(Self.report([fixture.drag, fixture.fling]))
    #expect(verdicts.map(\.verdict) == ["passed", "inconclusive", "passed"], "\(verdicts)")
    #expect(verdicts.map(\.attempt) == [nil, 0, nil])
    #expect(verdicts.map(\.latePanBeginFrames) == [nil, 7, nil])
    #expect(verdicts[1].failures.isEmpty)
  }

  /// The review's replay: 9 pt added to the fling's sample 1, in its top anchor and in the anchor's row
  /// (consistent geometry, a drawn jump).
  @Test func drawnJumpFails() throws {
    var fling = Self.fixture().fling
    let anchor = try #require(fling.samples[1].topAnchor)
    fling.samples[1].topAnchor = AnchorObservation(
      rowID: anchor.rowID, minY: (anchor.minY ?? 0) + 9, height: anchor.height,
      hiddenByClipping: anchor.hiddenByClipping)
    let index = try #require(fling.samples[1].rows.firstIndex { $0.rowID == anchor.rowID })
    let row = fling.samples[1].rows[index]
    fling.samples[1].rows[index] = RowObservation(
      rowID: row.rowID, minY: row.minY + 9, height: row.height, order: row.order, visible: row.visible)
    let verdict = try ReportRejudge.rejudge(Self.report([fling]))
    #expect(verdict.map(\.verdict) == ["failed"], "\(verdict)")
  }

  /// The review's replay: every timestamp zero. Neither phase is judged on it; one repeated timestamp is
  /// enough.
  @Test func zeroOrRepeatedTimestampsAreUnjudgeable() throws {
    var fixture = Self.fixture()
    for index in fixture.fling.samples.indices { fixture.fling.samples[index].timestamp = 0 }
    for index in fixture.drag.samples.indices { fixture.drag.samples[index].timestamp = 0 }
    var repeated = Self.fixture().fling
    repeated.samples[60].timestamp = repeated.samples[59].timestamp
    let verdicts = try ReportRejudge.rejudge(Self.report([fixture.drag, fixture.fling, repeated]))
    #expect(verdicts.map(\.verdict) == ["unjudgeable", "unjudgeable", "unjudgeable"], "\(verdicts)")
  }

  /// Without the judge input, or with a summary that differs from it, the phase is not judged.
  @Test func missingOrInconsistentInputIsUnjudgeable() throws {
    let fixture = Self.fixture()
    struct Stripped: Encodable {
      let stepIndex: Int
      let kind: ProbePhaseKind
      let samples: [ProbeSample]
    }
    struct Seed: Encodable {
      let seed: UInt64
      let phases: [Stripped]
    }
    struct Report: Encodable {
      let seeds: [Seed]
    }
    let stripped = try JSONEncoder().encode(
      Report(seeds: [Seed(seed: 1, phases: [Stripped(stepIndex: 7, kind: .fling, samples: fixture.fling.samples)])]))
    #expect(try ReportRejudge.rejudge(stripped).map(\.verdict) == ["unjudgeable"])
    var fewer = fixture.fling
    fewer.judgeInput.expectedFrames -= 1
    var lift = fixture.fling
    lift.liftIndex = (lift.liftIndex ?? 0) + 1
    var count = fixture.drag
    count.sampleCount += 1
    let verdicts = try ReportRejudge.rejudge(Self.report([fewer, lift, count]))
    #expect(verdicts.map(\.verdict) == ["unjudgeable", "unjudgeable", "unjudgeable"], "\(verdicts)")
  }

  /// A non-finite number does not decode: the command fails rather than judging it.
  @Test func nonFiniteNumbersDoNotDecode() throws {
    let data = try Self.report([Self.fixture().fling])
    let text = try #require(String(data: data, encoding: .utf8))
    let range = try #require(text.range(of: #""minY":"#))
    let broken = text.replacingCharacters(in: range, with: #""minY":NaN,"ignored":"#)
    #expect(throws: (any Error).self) { try ReportRejudge.rejudge(Data(broken.utf8)) }
  }
}
