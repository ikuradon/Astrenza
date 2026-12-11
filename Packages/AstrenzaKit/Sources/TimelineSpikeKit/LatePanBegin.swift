import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// A late UIKit pan begin in a real drag or fling (decision 0002, gate tooling; decision 0001's interaction
  /// retry policy).
  ///
  /// The simulator sometimes begins the list's pan gesture recognizer several frames after the finger passed the
  /// pan hysteresis, with the content still meanwhile; the judge then reports `contentDidNotFollowFinger`. Such
  /// an attempt is inconclusive instead (`ProbeFailureReason.latePanBegin`, repeated like any inconclusive
  /// interaction) only when the conditions below hold. They show that nothing in the app changed and that frames
  /// were on time between the touch-down and the pan begin; they cannot prove that UIKit caused the delay (an app
  /// gesture conflict looks the same), which is why the gate allows one per run:
  /// - the touches reached the app: every sample before the pan has the passive window recognizer's finger
  ///   position, taken while touching, and the touch-down position is recorded;
  /// - frames were on time: contiguous frame identities from the commit before the touch-down (the update right
  ///   before sample 0) through the pan's sample, no frame without a sample, and no interval in that range longer
  ///   than `FlingJudge.lateFactor` x the phase's median interval (the hitch threshold);
  /// - no batch applied and no row moved or resized: no store batch at all (content-only resolves included,
  ///   `ProbeSample.batchApplied`) from the commit before the touch-down through the pan's sample, no mutation
  ///   window (tagged batch, a batch tagged before the phase, an observed height change), no applied request or
  ///   scripted scroll there, and every sample before the pan shows the same rows at the same positions and
  ///   heights as the commit right before the touch-down;
  /// - the content follows once the pan begins: the judge found no other failure (the existing follow check
  ///   from the pan's frame on), and the anchor moved in at least `minimumFollowSamples` finger-down samples
  ///   after the pan's sample;
  /// - the pan began at most `maximumDelayFrames` (15 frames, 250 ms at 60 Hz) after the finger passed the
  ///   hysteresis.
  /// Otherwise it stays a failure. The strict candidate checker (`scripts/spike-report.py`) re-derives these
  /// conditions from the dumped samples and caps qualifying late pan begins at one per gate run.
  public enum LatePanBegin {
    /// The longest pan delay that qualifies: 15 frames (250 ms at 60 Hz). The observed simulator events were 7
    /// and 10 frames; a longer delay is the shape of an app gesture gate (long press, require-to-fail).
    public static let maximumDelayFrames = 15
    /// Finger-down samples after the pan's sample in which the content must follow (moved from where it was at
    /// the touch-down), so "the content follows" never rests on one sample.
    public static let minimumFollowSamples = 3
    /// Position and height difference that counts as a row move (pixel-aligned geometry).
    static let geometryTolerance = MutationWindows.heightTolerance

    /// Frames from the first sample with finger travel past `FingerLock.panHysteresis` to the frame the pan
    /// began in, when the phase's late pan begin qualifies (see the type's documentation); `nil` otherwise.
    static func qualifyingDelay(_ phase: ProbePhaseRecord, windows: MutationWindows) -> Int? {
      let samples = phase.samples
      guard let gesture = phase.gesture, gesture.panBegan, let panFrame = gesture.panBeganFrame,
        let touchDown = gesture.touchDownFingerY,
        let pan = samples.firstIndex(where: { $0.frame >= panFrame }), pan > 0
      else { return nil }
      let before = samples[..<pan]
      // Touches delivered to the app.
      guard before.allSatisfy({ $0.fingerY != nil && $0.touching }) else { return nil }
      // Frames on time up to the pan's sample.
      let median = FlingJudge.medianInterval(timestamps: samples.map(\.timestamp))
      guard median > 0, phase.framesWithoutSample == 0,
        (1...pan).allSatisfy({ index in
          samples[index].frame == samples[index - 1].frame + 1
            && samples[index].timestamp - samples[index - 1].timestamp <= FlingJudge.lateFactor * median
        })
      else { return nil }
      // No batch and no row movement from the touch-down to the pan begin.
      guard !windows.beforeStartAffected, !windows.any(in: 0...pan),
        samples[...pan].allSatisfy({ $0.appliedRequests.isEmpty && !$0.isTaggedChange && $0.intendedScrollDelta == 0 }),
        let reference = phase.preTouchSample, before.allSatisfy({ sameRows($0, reference) }),
        // The commit before the touch-down is the update right before sample 0, on time.
        samples[0].frame == reference.frame + 1,
        samples[0].timestamp - reference.timestamp <= FlingJudge.lateFactor * median,
        noBatch(from: reference, through: samples[...pan], lastBefore: phase.lastBatchFrameBeforeStart)
      else { return nil }
      // The content follows once the pan begins, finger down, in at least `minimumFollowSamples` samples.
      guard let start = samples[0].topAnchor, let startY = start.minY,
        samples[(pan + 1)...].filter({ sample in
          guard sample.touching, let anchor = sample.topAnchor, let y = anchor.minY else { return false }
          return anchor.rowID != start.rowID || abs(y - startY) > FingerLock.stillTolerance
        }).count >= minimumFollowSamples
      else { return nil }
      guard
        let passed = samples.first(where: { sample in
          sample.fingerY.map { abs($0 - touchDown) > FingerLock.panHysteresis } ?? false
        }), passed.frame < panFrame, panFrame - passed.frame <= maximumDelayFrames
      else { return nil }
      return panFrame - passed.frame
    }

    /// No store batch at all, content-only ones included (`ProbeSample.batchApplied`; unlogged decodes as applied), in
    /// the commit before the touch-down and the samples through the pan's, and the last batch before the phase
    /// (`lastBefore`) was presented before that commit.
    static func noBatch(from reference: ProbeSample, through samples: ArraySlice<ProbeSample>, lastBefore: Int?) -> Bool
    {
      !reference.batchApplied && samples.allSatisfy { !$0.batchApplied }
        && lastBefore.map { $0 < reference.frame } ?? true
    }

    /// The sample shows exactly the reference's rows, each at the same position and height.
    static func sameRows(_ sample: ProbeSample, _ reference: ProbeSample) -> Bool {
      let ids = sample.rows.map(\.rowID)
      guard ids.count == Set(ids).count, Set(ids) == Set(reference.rows.map(\.rowID)), !ids.isEmpty else {
        return false
      }
      return sample.rows.allSatisfy { row in
        guard let before = reference.uniqueRow(row.rowID) else { return false }
        return abs(row.minY - before.minY) <= geometryTolerance && abs(row.height - before.height) <= geometryTolerance
      }
    }
  }
#endif
