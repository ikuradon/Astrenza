import Foundation
import Testing

@testable import TimelineSpikeKit

/// Replays of the G1e review (B1): stalls and near-stalls next to a height change must fail, whatever the
/// stall predictor sees; late frames whose content is on the trajectory at their own timestamps pass.
struct G1eReplayTests {
  /// What happens on the perturbed sample: no motion, or one or two pixels (1/3 pt each on a 3x screen)
  /// in the direction of the deceleration.
  enum Motion: CaseIterable, CustomStringConvertible {
    case stall
    case onePixel
    case twoPixels

    var points: Double {
      switch self {
      case .stall: 0
      case .onePixel: 1.0 / 3
      case .twoPixels: 2.0 / 3
      }
    }

    var description: String {
      switch self {
      case .stall: "stall"
      case .onePixel: "1 px"
      case .twoPixels: "2 px"
      }
    }
  }

  struct Trace {
    let result: ProbePhaseResult
    /// Per sample: |row 0's top - the clean trace's (pixel-aligned) top at the sample's timestamp|.
    let offTrace: [Double]
  }

  /// The standard 60 Hz 3x fling (decay 0.998, as in `G1cReplayTests` B3). A batch is tagged on sample
  /// `change - 3` for the row directly above the anchor; the row presents +2 pt on sample `change`,
  /// compensated -2 pt so the anchor stays on its trajectory (an observed presentation change at
  /// `change`). Sample `change + after` is `delayMs` late; with `motion` it moves only that far from the
  /// previous sample, otherwise its content is on the deceleration at its own timestamp. Later samples
  /// are back on the deceleration (catch-up on the next sample). A delay of a frame or more is a skipped
  /// display frame: the rest of the trace is late by the same amount. `tagLead`: samples between the tag
  /// and the presentation (1 puts the samples right after the change in the batch's mutation window);
  /// `offset` moves the perturbed sample that far against the deceleration.
  func trace(
    change: Int = 43, after: Int, motion: Motion?, delayMs: Double, rule: Bool = true, tagLead: Int = 3,
    offset: Double = 0
  ) -> Trace {
    var built = TestGesture().build()
    let clean = TestList.samples(built.frames, scroll: true)
    let grown = (clean[change].topAnchor.map { TestList.order(of: $0.rowID) } ?? 0) - 1
    built.frames[change - tagLead].changed = [grown]
    for index in change..<built.frames.count {
      built.frames[index].heights[grown] += 2
      built.frames[index].shift -= 2
    }
    let target = change + after
    let delay = delayMs / 1_000
    for index in target..<built.frames.count where index == target || delay >= TestList.frameSeconds {
      built.frames[index].time += delay
      built.frames[index].top = TestList.aligned(built.decelerationTop(at: built.frames[index].time))
    }
    if let motion {
      let direction: Double = built.velocity < 0 ? -1 : 1
      built.frames[target].top = built.frames[target - 1].top + direction * motion.points
    }
    built.frames[target].top -= (built.velocity < 0 ? -1 : 1) * offset
    let samples = TestList.samples(built.frames, scroll: true)
    let record = TestList.record(.fling, samples, gesture: built.gesture, liftIndex: built.liftIndex, decay: 0.998)
    var evaluator = DeviationEvaluator()
    evaluator.judgesPostChangeWindows = rule
    let offTrace = built.frames.indices.map { index -> Double in
      guard index >= built.lift else { return 0 }
      let frame = built.frames[index]
      return abs(frame.top - TestList.aligned(built.decelerationTop(at: frame.time)))
    }
    return Trace(result: evaluator.evaluate(seed: 11, phase: record), offTrace: offTrace)
  }

  // MARK: B1 replays

  /// B1, first replay: the G1d late stall (sample 44, +9 ms) moves one pixel instead of holding still,
  /// then catches up on 45. 6 pt behind the clean trace on that callback; it passed at 0.579 pt.
  @Test func reviewReplayLateNearStallAfterChangeFails() {
    let replay = trace(after: 1, motion: .onePixel, delayMs: 9)
    // 6 pt behind the clean sample of that callback, 9 pt behind the clean trace at its late timestamp.
    #expect(abs(replay.offTrace[44] - 9) < 1.0 / 3 + 1e-9, "\(replay.offTrace[44])")
    #expect(replay.result.postChangeSamples.contains(44), "\(replay.result.postChangeSamples)")
    #expect(!replay.result.excusedSamples.contains(44), "\(replay.result.excusedSamples)")
    #expect(replay.result.verdict == .failed, "max \(replay.result.maxDeviation)")
    let failure = replay.result.failures.first { $0.sampleIndex == 44 }
    #expect(failure != nil, "\(replay.result.failures)")
    if case .deviationExceeded(let points) = failure?.reason {
      #expect(points > 6, "deviation \(points)")
    } else {
      Issue.record("sample 44 must fail on its deviation: \(String(describing: failure))")
    }
  }

  /// B1, second replay: sample 44 normal, 45 holds at 44's position on time (a stall two samples after the
  /// change, which the stall predictor cannot attribute to the change), 46 catches up. 5.667 pt behind the
  /// clean trace; it passed at 0.579 pt.
  @Test func reviewReplayStallTwoSamplesAfterChangeFails() {
    let replay = trace(after: 2, motion: .stall, delayMs: 0)
    #expect(abs(replay.offTrace[45] - 17.0 / 3) < 1.0 / 3 + 1e-9, "\(replay.offTrace[45])")
    #expect(replay.result.stalledSamples.contains(45), "\(replay.result.stalledSamples)")
    #expect(replay.result.unexcusedStalls.contains(45), "\(replay.result.unexcusedStalls)")
    #expect(replay.result.verdict == .failed, "max \(replay.result.maxDeviation)")
    let failure = replay.result.failures.first { $0.sampleIndex == 45 }
    if case .deviationExceeded(let points) = failure?.reason {
      #expect(points > 5, "deviation \(points)")
    } else {
      Issue.record("sample 45 must fail on its deviation: \(replay.result.failures)")
    }
  }

  /// Sensitivity: with the post-change rule off (the judge before G1e), both replays pass again, as in
  /// the review (max 0.579 pt, every perturbed sample excused).
  @Test func withoutThePostChangeRuleTheReplaysPass() {
    let late = trace(after: 1, motion: .onePixel, delayMs: 9, rule: false)
    #expect(late.result.passed, "\(late.result.failures) \(late.result.inconclusive)")
    #expect(late.result.excusedSamples == [44, 45, 46], "\(late.result.excusedSamples)")
    let stall = trace(after: 2, motion: .stall, delayMs: 0, rule: false)
    #expect(stall.result.passed, "\(stall.result.failures) \(stall.result.inconclusive)")
    #expect(stall.result.excusedSamples == [45, 46, 47], "\(stall.result.excusedSamples)")
    #expect(stall.result.unexcusedStalls.isEmpty)
    for result in [late.result, stall.result] {
      #expect(abs(result.maxDeviation - 0.579) < 0.001, "max \(result.maxDeviation)")
    }
  }

  // MARK: Grid around a change

  /// Stall, one- and two-pixel near-stalls at +1 to +4 samples after a change, 0, 4, 9, 11 and 17 ms late,
  /// at four speeds (changes early to late in the deceleration). Every trace that still passes stays
  /// within the threshold plus one pixel (`FlingJudge.stallMotion`, 1/3 pt: both traces are pixel
  /// aligned; plus `FlingJudge.geometryNoise` for floating point) of the clean trace on every sample, and
  /// no trace the earlier rule failed passes. At the speed of the review's replays (change at 43,
  /// about 6 pt per frame) every one of them fails.
  @Test(arguments: [43, 80, 100, 120])
  func nearStallsNextToAChangeStayOnTheCleanTraceOrFail(change: Int) {
    let tolerance = DeviationEvaluator().threshold + FlingJudge.stallMotion + FlingJudge.geometryNoise
    var passing: [String] = []
    for after in 1...4 {
      for motion in Motion.allCases {
        for delay in [0.0, 4, 9, 11, 17] {
          let replay = trace(change: change, after: after, motion: motion, delayMs: delay)
          let label = "change \(change) +\(after) \(motion) +\(Int(delay)) ms"
          // Never weaker than the earlier rule on failures: what it failed never passes.
          let earlier = trace(change: change, after: after, motion: motion, delayMs: delay, rule: false).result
          if earlier.verdict == .failed { #expect(replay.result.verdict != .passed, "\(label): \(earlier.verdict)") }
          guard replay.result.passed else { continue }
          passing.append(label)
          let worst = replay.offTrace.max() ?? 0
          #expect(worst <= tolerance, "\(label) passes \(worst) pt off the clean trace")
          #expect(change != 43, "\(label) passes at review speed")
        }
      }
    }
    if change == 43 { #expect(passing.isEmpty, "\(passing)") }
  }

  // MARK: Mutation-affected late samples in the window

  /// The batch is tagged one sample before it presents, so the samples right after the change are in its
  /// mutation window. A late sample there (+9 ms, or a skipped frame) whose content is on the deceleration
  /// at its own timestamp is judged against the last clean state's trajectory, an independent reference,
  /// and passes; the earlier rule left it inconclusive (`mutationOverlaps(.hitchWindow)`).
  @Test func mutationAffectedLateSampleOnTheTrajectoryPasses() {
    for delay in [9.0, 17] {
      for after in 1...2 {
        let replay = trace(after: after, motion: nil, delayMs: delay, tagLead: 1)
        let label = "+\(after) +\(Int(delay)) ms"
        #expect(replay.result.postChangeSamples.contains(43 + after), "\(label)")
        #expect(replay.result.passed, "\(label): \(replay.result.failures) \(replay.result.inconclusive)")
        let earlier = trace(after: after, motion: nil, delayMs: delay, rule: false, tagLead: 1).result
        #expect(
          earlier.inconclusiveReasons.contains(.mutationOverlaps(.hitchWindow)), "\(label): \(earlier.inconclusive)")
      }
    }
  }

  /// The same sample 1.5 pt behind the deceleration fails (not inconclusive).
  @Test func mutationAffectedLateSampleOffTheTrajectoryFails() {
    for delay in [9.0, 17] {
      for after in 1...2 {
        let replay = trace(after: after, motion: nil, delayMs: delay, tagLead: 1, offset: 1.5)
        let label = "+\(after) +\(Int(delay)) ms"
        #expect(replay.result.verdict == .failed, "\(label): max \(replay.result.maxDeviation)")
        #expect(replay.result.failures.contains { $0.sampleIndex == 43 + after }, "\(label): \(replay.result.failures)")
      }
    }
  }

  // MARK: Negatives

  /// Clean traces pass, with the change and without it.
  @Test func cleanTracesPass() {
    let changed = trace(after: 1, motion: nil, delayMs: 0)
    #expect(changed.result.passed, "\(changed.result.failures) \(changed.result.inconclusive)")
    #expect(changed.result.observedChanges.contains(43))
    #expect(changed.result.postChangeSamples == [44, 45, 46, 47], "\(changed.result.postChangeSamples)")
    let built = TestGesture().build()
    let plain = TestList.evaluate(
      TestList.record(
        .fling, TestList.samples(built.frames, scroll: true), gesture: built.gesture, liftIndex: built.liftIndex,
        decay: 0.998))
    #expect(plain.passed, "\(plain.failures)")
    #expect(plain.postChangeSamples.isEmpty)
  }

  /// Genuinely late frames next to a change (a late callback, or a skipped display frame) whose content is
  /// on the deceleration at their own timestamps pass, at every distance from the change and speed.
  @Test(arguments: [43, 80, 100, 120])
  func lateFramesOnTheTrajectoryNextToAChangePass(change: Int) {
    for after in 1...4 {
      for delay in [9.0, 11, 17] {
        let replay = trace(change: change, after: after, motion: nil, delayMs: delay)
        #expect(
          replay.result.passed,
          "change \(change) +\(after) +\(Int(delay)) ms: \(replay.result.failures) \(replay.result.inconclusive)")
      }
    }
  }

  /// Disturbed samples make the window last until the first clean on-time sample at or after the fourth
  /// after the change: a stall four samples after it, behind mutation-affected and late samples, is
  /// still judged.
  @Test func windowLastsUntilACleanOnTimeSample() {
    var built = TestGesture().build()
    let clean = TestList.samples(built.frames, scroll: true)
    let grown = (clean[43].topAnchor.map { TestList.order(of: $0.rowID) } ?? 0) - 1
    built.frames[40].changed = [grown]
    for index in 43..<built.frames.count {
      built.frames[index].heights[grown] += 2
      built.frames[index].shift -= 2
    }
    // 44 and 45 on time but mutation-affected by a second batch tagged on 42 (not clean); 46 late on
    // the trajectory; 47 stalls on time.
    built.frames[42].changed = [grown - 1]
    built.frames[46].time += 0.009
    built.frames[46].top = TestList.aligned(built.decelerationTop(at: built.frames[46].time))
    built.frames[47].top = built.frames[46].top
    let samples = TestList.samples(built.frames, scroll: true)
    let record = TestList.record(.fling, samples, gesture: built.gesture, liftIndex: built.liftIndex, decay: 0.998)
    let result = TestList.evaluate(record)
    #expect(result.postChangeSamples.contains(47), "\(result.postChangeSamples)")
    #expect(!result.excusedSamples.contains(47), "\(result.excusedSamples)")
    #expect(result.verdict == .failed, "\(result.failures) \(result.inconclusive)")
    #expect(result.failures.contains { $0.sampleIndex == 47 }, "\(result.failures)")
  }

  /// Hitch windows opened before a change never cover the post-change window: a late sample right before
  /// the change would excuse the samples after it under the earlier rule.
  @Test func hitchWindowsBeforeAChangeDoNotCoverIt() {
    var built = TestGesture().build()
    let clean = TestList.samples(built.frames, scroll: true)
    let grown = (clean[43].topAnchor.map { TestList.order(of: $0.rowID) } ?? 0) - 1
    for index in 43..<built.frames.count {
      built.frames[index].heights[grown] += 2
      built.frames[index].shift -= 2
    }
    built.frames[43].time += 0.009
    built.frames[43].top = TestList.aligned(built.decelerationTop(at: built.frames[43].time))
    let samples = TestList.samples(built.frames, scroll: true)
    let record = TestList.record(.fling, samples, gesture: built.gesture, liftIndex: built.liftIndex, decay: 0.998)
    let windows = MutationWindows(record: record, crossCheckGeometry: true)
    var context = PhaseContext(seed: 11, phase: record, windows: windows)
    let chain = DeviationEvaluator().buildChain(&context)
    let origin = FlingOnset.origin(samples: samples, lift: built.lift)
    let legacy = FlingSampleClasses(
      samples: samples, chain: chain, from: origin, windows: windows, postChangeRule: false)
    let classes = FlingSampleClasses(
      samples: samples, chain: chain, from: origin, windows: windows, postChangeRule: true)
    #expect(windows.observedChanges.contains(43))
    #expect(legacy.excused[44] && legacy.excused[45], "\(legacy.excused[42...46])")
    #expect(classes.postChange[44] && classes.postChange[46])
    #expect(!classes.excused[44] && !classes.excused[45], "\(classes.excused[42...46])")
    #expect(classes.calibrationExcluded == legacy.excused)
  }
}
