import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Judges the drags and flings of a run report again from its dumped samples and judge input
  /// (`ProbeJudgeInput`), with the same evaluator the probe used, instead of trusting the reported verdict.
  /// The strict candidate checker runs it on the probe report (`spike-rejudge`) and requires every final
  /// drag and fling to pass; earlier attempts of a repeated interaction are judged too (late pan begins,
  /// `LatePanBegin`, are counted from them).
  public enum ReportRejudge {
    /// The verdict of one attempt of a phase judged again.
    public struct Verdict: Codable, Sendable, Equatable {
      public let seed: UInt64
      public let step: Int
      public let kind: ProbePhaseKind
      /// `nil` for the final attempt (the phase itself); else the index of an earlier attempt in the phase's
      /// `attempts`, oldest first.
      public var attempt: Int?
      /// `passed`, `failed` or `inconclusive`; `unjudgeable` when the report lacks what the judge needs
      /// (`problem` says what).
      public let verdict: String
      public let maxDeviation: Double?
      public let failures: [String]
      public let inconclusive: [String]
      public let problem: String?
      /// The pan delay in frames when the attempt is inconclusive for a late pan begin
      /// (`ProbeFailureReason.latePanBegin`).
      public var latePanBeginFrames: Int?
      /// The samples at which the pinned anchor changed, of them the handoffs at a batch that changed the old
      /// anchor's height (judged on the new anchor, `AnchorHandoff.batchSuccessor`) and the illegal ones; the
      /// hold check reads the anchor's travel across each the way the judge classified it.
      public var handoffs: [Int] = []
      public var batchHandoffs: [Int] = []
      public var illegalHandoffs: [Int] = []
      /// Fling: the fitted onset's residual at the first deceleration sample (`ProbePhaseResult.onsetResidual`).
      public var onsetResidual: Double?
    }

    /// The kinds judged again.
    public static let kinds: Set<ProbePhaseKind> = [.drag, .fling]

    /// Every phase of `kinds` in the report, in order, each followed by its earlier attempts (oldest first).
    /// Throws when the report does not decode (a non-finite number, a missing field the judge needs).
    public static func rejudge(_ data: Data, evaluator: DeviationEvaluator = DeviationEvaluator()) throws -> [Verdict] {
      let report = try JSONDecoder().decode(RejudgedReport.self, from: data)
      return report.seeds.flatMap { seed in
        seed.phases.filter { kinds.contains($0.kind) }.flatMap { phase in
          [judge(phase, seed: seed.seed, evaluator: evaluator)]
            + (phase.attempts ?? []).enumerated().map { index, attempt in
              var verdict = judge(attempt, seed: seed.seed, evaluator: evaluator)
              verdict.attempt = index
              return verdict
            }
        }
      }
    }

    static func judge(_ phase: RejudgedPhase, seed: UInt64, evaluator: DeviationEvaluator) -> Verdict {
      let unjudgeable = { (problem: String) in
        Verdict(
          seed: seed, step: phase.stepIndex, kind: phase.kind, verdict: "unjudgeable", maxDeviation: nil, failures: [],
          inconclusive: [], problem: problem)
      }
      guard let samples = phase.samples, !samples.isEmpty else { return unjudgeable("no dumped samples") }
      guard let input = phase.judgeInput else { return unjudgeable("no judge input") }
      // Real sample times: one presentation per sample, each later than the one before (a drag is judged
      // by frame, a fling by time; neither is judged on made-up times).
      if zip(samples.dropFirst(), samples).contains(where: { $0.timestamp <= $1.timestamp }) {
        return unjudgeable("sample timestamps do not increase")
      }
      // The summary the report shows must be the input the phase is judged with.
      if let mismatch = phase.mismatch(with: input, sampleCount: samples.count) { return unjudgeable(mismatch) }
      let result = evaluator.evaluate(
        seed: seed, phase: input.record(stepIndex: phase.stepIndex, kind: phase.kind, samples: samples))
      var verdict = Verdict(
        seed: seed, step: phase.stepIndex, kind: phase.kind, verdict: result.verdict.rawValue,
        maxDeviation: result.maxDeviation, failures: result.failures.map(\.description),
        inconclusive: result.inconclusive.map(\.description), problem: nil)
      verdict.latePanBeginFrames =
        result.inconclusive.lazy.compactMap { failure -> Int? in
          if case .latePanBegin(let frames) = failure.reason { frames } else { nil }
        }.first
      verdict.handoffs = result.handoffs
      verdict.batchHandoffs = result.batchHandoffs
      verdict.illegalHandoffs = result.illegalHandoffs
      verdict.onsetResidual = result.onsetResidual
      return verdict
    }
  }

  /// The parts of a run report `ReportRejudge` reads.
  struct RejudgedReport: Decodable {
    let seeds: [RejudgedSeed]
  }

  struct RejudgedSeed: Decodable {
    let seed: UInt64
    let phases: [RejudgedPhase]
  }

  struct RejudgedPhase: Decodable {
    let stepIndex: Int
    let kind: ProbePhaseKind
    let sampleCount: Int?
    let expectedFrames: Int?
    let coveredFrames: Int?
    let liftIndex: Int?
    let gesture: GestureRecord?
    let samples: [ProbeSample]?
    let judgeInput: ProbeJudgeInput?
    /// Earlier attempts of a repeated interaction, oldest first.
    let attempts: [RejudgedPhase]?

    private enum CodingKeys: String, CodingKey {
      case stepIndex, kind, sampleCount, expectedFrames, coveredFrames, liftIndex, gesture, samples, judgeInput,
        attempts
    }

    /// Only phases of `ReportRejudge.kinds` are read beyond their step and kind.
    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      stepIndex = try container.decode(Int.self, forKey: .stepIndex)
      kind = try container.decode(ProbePhaseKind.self, forKey: .kind)
      let judged = ReportRejudge.kinds.contains(kind)
      sampleCount = judged ? try container.decodeIfPresent(Int.self, forKey: .sampleCount) : nil
      expectedFrames = judged ? try container.decodeIfPresent(Int.self, forKey: .expectedFrames) : nil
      coveredFrames = judged ? try container.decodeIfPresent(Int.self, forKey: .coveredFrames) : nil
      liftIndex = judged ? try container.decodeIfPresent(Int.self, forKey: .liftIndex) : nil
      gesture = judged ? try container.decodeIfPresent(GestureRecord.self, forKey: .gesture) : nil
      samples = judged ? try container.decodeIfPresent([ProbeSample].self, forKey: .samples) : nil
      judgeInput = judged ? try container.decodeIfPresent(ProbeJudgeInput.self, forKey: .judgeInput) : nil
      attempts = judged ? try container.decodeIfPresent([RejudgedPhase].self, forKey: .attempts) : nil
    }

    /// How the reported summary differs from the judge input, if it does.
    func mismatch(with input: ProbeJudgeInput, sampleCount count: Int) -> String? {
      if sampleCount != count { return "sample count \(String(describing: sampleCount)) for \(count) dumped samples" }
      if expectedFrames != input.expectedFrames || coveredFrames != input.coveredFrames {
        return "reported frames \(String(describing: coveredFrames))/\(String(describing: expectedFrames)) differ "
          + "from the judge input's \(String(describing: input.coveredFrames))/\(input.expectedFrames)"
      }
      if gesture != input.gesture { return "reported gesture differs from the judge input's" }
      if kind == .fling && liftIndex != input.liftIndex { return "reported lift differs from the judge input's" }
      return nil
    }
  }
#endif
