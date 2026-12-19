import Foundation
import Testing

@testable import TimelineSpikeKit

/// The fling's release credit (`DeviationEvaluator.releaseShortfall`, `FlingWalker`) and the rows against each other
/// (`DeviationEvaluator.judgeRowGaps`) on three recorded flings of the local gate
/// (`Tests/Fixtures/RecordedTraces`): seed 15, whose release UIKit applied a few milliseconds into the first
/// deceleration frame (the first step fell short while every row moved with the post), seed 11, a clean onset, and
/// seed 10, whose pin is handed over in the second deceleration step. A jump of the post, alone or with some rows,
/// fails on the chain or against the rows around it, the incoming post of a handoff included; a shift of the whole
/// list fails frame to frame unless it has a release's shape.
struct FlingReleaseTests {
  static let release = "fling passed: release a few milliseconds into the first deceleration frame"
  static let clean = "fling passed: clean onset"
  static let handoff = "fling passed: onset handoff"

  static func recorded(_ name: String = release) throws -> ProbePhaseRecord {
    let trace = try #require(try RecordedTraces.load().first { $0.name == name })
    return trace.record
  }

  static func evaluate(_ record: ProbePhaseRecord, evaluator: DeviationEvaluator = DeviationEvaluator())
    -> ProbePhaseResult
  {
    evaluator.evaluate(seed: 15, phase: record)
  }

  /// The rows a shift moves: the post (the row pinned at the lift), the post and the row after it, or every row.
  enum Rows {
    case post
    case postAndNext
    case wholeList
  }

  /// `record` with `rows` moved by `plan[index]` points in each sample `index` the plan names (their markers in
  /// the rows, and in the top anchor while it names one of them).
  static func shifted(_ record: ProbePhaseRecord, _ rows: Rows, plan: [Int: Double]) throws -> ProbePhaseRecord {
    let lift = try #require(record.liftIndex)
    let post = try #require(record.samples[lift].topAnchor?.rowID)
    let order = try #require(record.samples[lift].order(of: post))
    let next = record.samples[lift].rows.first { $0.order == order + 1 }?.rowID
    let moves = { (row: TimelineRowID) in
      switch rows {
      case .post: row == post
      case .postAndNext: row == post || row == next
      case .wholeList: true
      }
    }
    return shifted(record) { index, row in moves(row) ? plan[index] ?? 0 : 0 }
  }

  /// `record` with each row moved by `offset(sample, row)` points (its marker in the rows, and in the top anchor
  /// while it names the row).
  static func shifted(
    _ record: ProbePhaseRecord, by offset: (Int, TimelineRowID) -> Double
  ) -> ProbePhaseRecord {
    edited(record) { samples in
      for index in samples.indices {
        var sample = samples[index]
        sample.rows = sample.rows.map { row in
          RowObservation(
            rowID: row.rowID, minY: row.minY + offset(index, row.rowID), height: row.height, order: row.order,
            visible: row.visible)
        }
        if let anchor = sample.topAnchor, let minY = anchor.minY {
          sample.topAnchor = AnchorObservation(
            rowID: anchor.rowID, minY: minY + offset(index, anchor.rowID), height: anchor.height,
            hiddenByClipping: anchor.hiddenByClipping)
        }
        samples[index] = sample
      }
    }
  }

  /// The first handoff after the lift: its sample and the incoming post.
  static func firstHandoff(_ record: ProbePhaseRecord) throws -> (index: Int, incoming: TimelineRowID) {
    let lift = try #require(record.liftIndex)
    let samples = record.samples
    let index = try #require(
      samples.indices.first { $0 > lift && samples[$0].topAnchor?.rowID != samples[$0 - 1].topAnchor?.rowID })
    return (index, try #require(samples[index].topAnchor?.rowID))
  }

  /// From the handoff at `index` on, the incoming post moves by `incoming` points and every other row but the
  /// outgoing post by `others`; with `uniform`, every row also moves by that much from the first deceleration
  /// sample on (a release's shape on its own).
  static func handoffJump(
    _ record: ProbePhaseRecord, at index: Int, incoming: Double, others: Double, uniform: Double = 0
  ) throws -> ProbePhaseRecord {
    let lift = try #require(record.liftIndex)
    let outgoing = try #require(record.samples[index - 1].topAnchor?.rowID)
    let post = try #require(record.samples[index].topAnchor?.rowID)
    return shifted(record) { sample, row in
      let release = sample > lift ? uniform : 0
      guard sample >= index, row != outgoing else { return release }
      return release + (row == post ? incoming : others)
    }
  }

  /// `points` in every sample from `start` (through `end`, else the last).
  static func plan(_ points: Double, from start: Int, through end: Int? = nil, count: Int) -> [Int: Double] {
    Dictionary(uniqueKeysWithValues: (start...(end ?? count - 1)).map { ($0, points) })
  }

  static func shifted(
    _ record: ProbePhaseRecord, by points: Double, from start: Int, through end: Int? = nil, wholeList: Bool = false
  ) throws -> ProbePhaseRecord {
    try shifted(
      record, wholeList ? .wholeList : .post, plan: plan(points, from: start, through: end, count: record.samples.count)
    )
  }

  /// Whether `result` fails at `sample` by `points` (to 1e-6).
  static func fails(_ result: ProbePhaseResult, at sample: Int, by points: Double) -> Bool {
    result.failures.contains { failure in
      guard failure.sampleIndex == sample, case .deviationExceeded(let deviation) = failure.reason else { return false }
      return abs(deviation - points) < 1e-6
    }
  }

  // MARK: - The recorded release

  @Test func aReleaseIntoTheFirstFramePasses() throws {
    let record = try Self.recorded()
    let lift = try #require(record.liftIndex)
    #expect(FlingOnset.origin(samples: record.samples, lift: lift) == lift, "the finger moved into the lift sample")
    let result = Self.evaluate(record)
    #expect(result.verdict == .passed, "\(result.failures) \(result.inconclusive)")
    // The first step fell short of the fit by most of the threshold: the case, not a clean onset.
    #expect(try #require(result.onsetResidual) < -0.8)
  }

  /// Without the credit the second step is judged frame to frame against the short first step and reads the
  /// shortfall as a jump.
  @Test func withoutTheReleaseCreditTheSecondStepFails() throws {
    let record = try Self.recorded()
    let lift = try #require(record.liftIndex)
    var uncredited = DeviationEvaluator()
    uncredited.creditsRelease = false
    let result = Self.evaluate(record, evaluator: uncredited)
    #expect(result.verdict == .failed)
    #expect(result.failures.allSatisfy { $0.sampleIndex == lift + 2 }, "\(result.failures)")
  }

  /// The post alone jumps by 1.2 pt at the onset, the rows around it do not: whichever step it starts in and
  /// whichever way it goes, the phase fails.
  @Test func aJumpOfThePostAloneAtTheOnsetFails() throws {
    let record = try Self.recorded()
    let origin = try #require(record.liftIndex)
    for start in (origin + 1)...(origin + 3) {
      for points in [1.2, -1.2] {
        let result = Self.evaluate(try Self.shifted(record, by: points, from: start))
        #expect(result.verdict == .failed, "\(points) pt from sample \(start)")
      }
    }
  }

  /// A jump of the post alone with the fling, in the first step, by about what UIKit's release left short: the
  /// post then follows a clean decay from the origin, and the rows around it show that it moved 1.2 pt against them.
  /// The chain follows the post, so without the row gaps the phase passes: the check adds this failure. The release
  /// credit is not given (not every row moved as the chain).
  @Test func aJumpThatCancelsTheShortFirstStepFailsOnTheRows() throws {
    let record = try Self.recorded()
    let origin = try #require(record.liftIndex)
    let jump = try Self.shifted(record, by: -1.2, from: origin + 1)
    let result = Self.evaluate(jump)
    #expect(result.verdict == .failed)
    #expect(
      result.failures.contains { $0.anchor == "rows" } && Self.fails(result, at: origin + 1, by: 1.2),
      "\(result.failures)")
    var withoutRows = DeviationEvaluator()
    withoutRows.judgesRowGaps = false
    let unchecked = Self.evaluate(jump, evaluator: withoutRows)
    #expect(unchecked.verdict == .passed, "\(unchecked.failures)")
  }

  /// The fault matrix's shifts of the whole list at the first deceleration step (permanent 1.5 pt against the
  /// fling, one commit of 2 pt either way) still fail: the first falls short beyond what 3 ms of release explain,
  /// the second is caught up in the next step.
  @Test func theFaultMatrixShiftsOfTheWholeListAtTheFirstStepFail() throws {
    let record = try Self.recorded()
    let first = try #require(record.liftIndex) + 1
    let permanent = Self.evaluate(try Self.shifted(record, by: 1.5, from: first, wholeList: true))
    #expect(permanent.verdict == .failed)
    for points in [2.0, -2.0] {
      let transient = Self.evaluate(try Self.shifted(record, by: points, from: first, through: first, wholeList: true))
      #expect(transient.verdict == .failed, "one commit of \(points) pt")
    }
  }

  /// The credit is at most what 3 ms of release cover at the fitted speed (1.31 pt here). With 1/3 pt more against
  /// the fling in the first step the shortfall is beyond it: the second step gets no credit and fails frame to
  /// frame against the short first step (besides the fit, which that step also leaves). With 1/3 pt less it is
  /// credited and passes.
  @Test func theCreditIsBoundedByTheReleaseDelay() throws {
    let record = try Self.recorded()
    let first = try #require(record.liftIndex) + 1
    let longer = Self.evaluate(try Self.shifted(record, by: 1.0 / 3, from: first, wholeList: true))
    #expect(longer.verdict == .failed)
    #expect(Self.fails(longer, at: first + 1, by: 1.5256938627112504), "\(longer.failures)")
    let shorter = Self.evaluate(try Self.shifted(record, by: -1.0 / 3, from: first, wholeList: true))
    #expect(shorter.verdict == .passed, "\(shorter.failures) \(shorter.inconclusive)")
  }

  // MARK: - A clean onset

  /// The post moves 1/3 pt one way in the lift sample and 1.2 pt the other way from the second step on, so its
  /// offset from the rows changes by 1.2 pt from the lift to the second step while it never drifts more than
  /// 0.87 pt from where it started: the offset is judged by its signed changes, not by its distance from the
  /// start.
  @Test func aSmallMoveOfThePostDoesNotHideALargerOneBack() throws {
    let record = try Self.recorded(Self.clean)
    let lift = try #require(record.liftIndex)
    #expect(FlingOnset.origin(samples: record.samples, lift: lift) == lift)
    var plan = Self.plan(1.2, from: lift + 2, count: record.samples.count)
    plan[lift] = 1.0 / 3
    let jump = try Self.shifted(record, .post, plan: plan)
    let result = Self.evaluate(jump)
    #expect(result.verdict == .failed)
    #expect(Self.fails(result, at: lift + 2, by: 1.2), "\(result.failures)")
    var withoutRows = DeviationEvaluator()
    withoutRows.judgesRowGaps = false
    #expect(!Self.fails(Self.evaluate(jump, evaluator: withoutRows), at: lift + 2, by: 1.2))
  }

  /// The post and the row after it jump together, the other rows on screen do not: those rows show the jump,
  /// whichever step it starts in.
  @Test func theRowsBesideThePostShowAJumpItsNeighbourMadeToo() throws {
    let record = try Self.recorded(Self.clean)
    let lift = try #require(record.liftIndex)
    for (start, points) in [(lift + 2, 4.0 / 3), (lift + 1, 1.2)] {
      let jump = try Self.shifted(
        record, .postAndNext, plan: Self.plan(points, from: start, count: record.samples.count))
      let result = Self.evaluate(jump)
      #expect(result.verdict == .failed, "\(points) pt from sample \(start)")
      #expect(Self.fails(result, at: start, by: points), "\(result.failures)")
    }
  }

  /// A shift of the whole list after the lift has no release's shape and fails frame to frame: from the second
  /// step on (the first step's own displacement is the second step's reference), or for one commit in the first.
  @Test func aShiftOfTheWholeListAfterTheLiftFailsFrameToFrame() throws {
    let record = try Self.recorded(Self.clean)
    let lift = try #require(record.liftIndex)
    let count = record.samples.count
    let later = Self.evaluate(
      try Self.shifted(record, .wholeList, plan: Self.plan(4.0 / 3, from: lift + 2, count: count)))
    #expect(later.verdict == .failed)
    #expect(later.failures.contains { $0.sampleIndex == lift + 2 }, "\(later.failures)")
    for points in [-2.0 / 3, -1.0] {
      let once = Self.evaluate(try Self.shifted(record, .wholeList, plan: [lift + 1: points]))
      #expect(once.verdict == .failed, "one commit of \(points) pt")
    }
  }

  /// The whole list falls 2/3 pt short in the first step and catches up in the second: the steps after the first
  /// do not agree on a shortfall, so there is no release to credit and the second step fails frame to frame.
  @Test func aFirstStepCaughtUpInTheNextGetsNoCredit() throws {
    let record = try Self.recorded(Self.clean)
    let lift = try #require(record.liftIndex)
    var plan = Self.plan(-1.0 / 3, from: lift + 3, count: record.samples.count)
    plan[lift + 1] = 2.0 / 3
    let result = Self.evaluate(try Self.shifted(record, .wholeList, plan: plan))
    #expect(result.verdict == .failed)
    #expect(result.failures.contains { $0.sampleIndex == lift + 2 }, "\(result.failures)")
  }

  // MARK: - Handoffs

  /// The pin is handed over in the second deceleration step. The whole list falling 1 pt short in the first step is
  /// a release's shape here and passes; with the incoming post 2/3 pt further from the handoff on, not every row
  /// moved with the post, so there is no credit and the second step fails frame to frame, as without the credit.
  /// With another 2/3 pt three samples later, its offset from the rows around it has changed by 4/3 pt.
  @Test func theReleaseCreditNeedsTheIncomingPostToMoveWithTheList() throws {
    let record = try Self.recorded(Self.handoff)
    let lift = try #require(record.liftIndex)
    let handoff = try Self.firstHandoff(record)
    #expect(handoff.index == lift + 2)
    let release = Self.evaluate(try Self.handoffJump(record, at: handoff.index, incoming: 0, others: 0, uniform: 1))
    #expect(release.verdict == .passed, "\(release.failures) \(release.inconclusive)")
    let moved = Self.evaluate(
      try Self.handoffJump(record, at: handoff.index, incoming: 2.0 / 3, others: 0, uniform: 1))
    #expect(Self.fails(moved, at: handoff.index, by: 1.2361226677244872), "\(moved.failures)")
    let twice = Self.evaluate(
      Self.shifted(record) { sample, row in
        guard sample > lift else { return 0 }
        guard row == handoff.incoming, sample >= handoff.index else { return 1 }
        return sample >= handoff.index + 3 ? 1 + 4.0 / 3 : 1 + 2.0 / 3
      })
    #expect(twice.verdict == .failed)
    #expect(Self.fails(twice, at: handoff.index + 3, by: 4.0 / 3), "\(twice.failures)")
  }

  /// At the handoff the incoming post moves 2/3 pt one way and every other row on screen 2/3 pt the other, while
  /// the outgoing post keeps its place: each is within 2/3 pt of the outgoing post, on which the chain measures the
  /// step, but the post the user reads moved 4/3 pt against the rows around it in one frame. With a release's shape
  /// before it too. Without the check of the rows against each other the phase passes: the incoming post's step is
  /// within 2/3 pt of the chain's.
  @Test func aJumpOfTheIncomingPostAgainstTheRowsAroundItFails() throws {
    let record = try Self.recorded(Self.handoff)
    let handoff = try Self.firstHandoff(record)
    for uniform in [0.0, 1.0] {
      let jump = try Self.handoffJump(record, at: handoff.index, incoming: 2.0 / 3, others: -2.0 / 3, uniform: uniform)
      let result = Self.evaluate(jump)
      #expect(result.verdict == .failed)
      #expect(Self.fails(result, at: handoff.index, by: 4.0 / 3), "\(uniform): \(result.failures)")
    }
    var withoutRows = DeviationEvaluator()
    withoutRows.judgesRowGaps = false
    let alone = try Self.handoffJump(record, at: handoff.index, incoming: 2.0 / 3, others: -2.0 / 3)
    let unchecked = Self.evaluate(alone, evaluator: withoutRows)
    #expect(unchecked.verdict == .passed, "\(unchecked.failures) \(unchecked.inconclusive)")
  }

  /// The same jump at a handoff after the onset span, in the recorded release: its first four steps are rigid and
  /// credited, and the rows are judged against each other to the end of the phase.
  @Test func aJumpAtALaterHandoffFails() throws {
    let record = try Self.recorded()
    let handoff = try Self.firstHandoff(record)
    let jump = try Self.handoffJump(record, at: handoff.index, incoming: 2.0 / 3, others: -2.0 / 3)
    let result = Self.evaluate(jump)
    #expect(result.verdict == .failed)
    #expect(Self.fails(result, at: handoff.index, by: 4.0 / 3), "\(result.failures)")
    var withoutRows = DeviationEvaluator()
    withoutRows.judgesRowGaps = false
    let unchecked = Self.evaluate(jump, evaluator: withoutRows)
    #expect(unchecked.verdict == .passed, "\(unchecked.failures) \(unchecked.inconclusive)")
  }
}

extension FlingReleaseTests {
  /// `record` with its samples changed by `edit`.
  static func edited(_ record: ProbePhaseRecord, _ edit: (inout [ProbeSample]) -> Void) -> ProbePhaseRecord {
    var samples = record.samples
    edit(&samples)
    var copy = ProbePhaseRecord(
      stepIndex: record.stepIndex, kind: record.kind, checksSecondaryAnchor: record.checksSecondaryAnchor,
      viewport: record.viewport, expectedFrames: record.expectedFrames, coveredFrames: record.coveredFrames,
      samples: samples, savedAnchorMinY: record.savedAnchorMinY, decayPerMillisecond: record.decayPerMillisecond,
      framesWithoutSample: record.framesWithoutSample, gesture: record.gesture, liftIndex: record.liftIndex,
      commitsSinceChangeBeforeStart: record.commitsSinceChangeBeforeStart, preTouchSample: record.preTouchSample)
    copy.savedAnchorOffset = record.savedAnchorOffset
    copy.lastBatchFrameBeforeStart = record.lastBatchFrameBeforeStart
    return copy
  }
}
