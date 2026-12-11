import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Everything the evaluator judges a phase with besides its step, kind and samples (`ProbePhaseRecord`).
  /// A run report exports it next to the dumped samples, so the phase can be judged again from the report
  /// alone (`ReportRejudge`).
  public struct ProbeJudgeInput: Hashable, Sendable, Codable {
    public var checksSecondaryAnchor: Bool
    public var viewport: ProbeViewport
    public var expectedFrames: Int
    public var coveredFrames: Int?
    public var savedAnchorMinY: Double?
    public var savedAnchorOffset: Double?
    /// The decay factor the phase was judged with when fixed up front (`nil`: calibrated from the samples).
    public var decayPerMillisecond: Double?
    public var framesWithoutSample: Int
    public var gesture: GestureRecord?
    public var liftIndex: Int?
    public var commitsSinceChangeBeforeStart: Int?
    public var preTouchSample: ProbeSample?
    public var lastBatchFrameBeforeStart: Int?

    public init(_ record: ProbePhaseRecord) {
      checksSecondaryAnchor = record.checksSecondaryAnchor
      viewport = record.viewport
      expectedFrames = record.expectedFrames
      coveredFrames = record.coveredFrames
      savedAnchorMinY = record.savedAnchorMinY
      savedAnchorOffset = record.savedAnchorOffset
      decayPerMillisecond = record.decayPerMillisecond
      framesWithoutSample = record.framesWithoutSample
      gesture = record.gesture
      liftIndex = record.liftIndex
      commitsSinceChangeBeforeStart = record.commitsSinceChangeBeforeStart
      preTouchSample = record.preTouchSample
      lastBatchFrameBeforeStart = record.lastBatchFrameBeforeStart
    }

    /// The record the phase was judged from.
    public func record(stepIndex: Int, kind: ProbePhaseKind, samples: [ProbeSample]) -> ProbePhaseRecord {
      var record = ProbePhaseRecord(
        stepIndex: stepIndex, kind: kind, checksSecondaryAnchor: checksSecondaryAnchor, viewport: viewport,
        expectedFrames: expectedFrames, coveredFrames: coveredFrames, samples: samples,
        savedAnchorMinY: savedAnchorMinY,
        decayPerMillisecond: decayPerMillisecond, framesWithoutSample: framesWithoutSample, gesture: gesture,
        liftIndex: liftIndex, commitsSinceChangeBeforeStart: commitsSinceChangeBeforeStart,
        preTouchSample: preTouchSample)
      record.savedAnchorOffset = savedAnchorOffset
      record.lastBatchFrameBeforeStart = lastBatchFrameBeforeStart
      return record
    }
  }
#endif
