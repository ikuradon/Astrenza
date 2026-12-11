import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Scripted scroll: the anchor chain against the requested deltas (`DeviationEvaluator`).
  extension DeviationEvaluator {
    // MARK: Scripted scroll: chain motion = -(sum of intended deltas)

    /// The residual of a sample is `position - start + intended` (0 when the content moved exactly as
    /// requested). On a handoff the incoming row is judged in the same reference: its residual is the
    /// previous residual plus its own step plus the requested delta, so an error split between the outgoing
    /// row's step and the incoming row's disagreement adds up. From the handoff on the chain carries the
    /// incoming row's residual (the row the user reads from now on). On changed geometry (a mutation window
    /// or an observed height change) without an independent incoming reference the phase is inconclusive.
    func evaluateScripted(_ context: inout PhaseContext) {
      let chain = buildChain(&context)
      context.handoffs = chain.handoffs
      let samples = context.phase.samples
      var base: Double?
      var intended = 0.0
      var carried = 0.0
      var previousResidual = 0.0
      for (index, sample) in samples.enumerated() {
        guard let position = chain.positions[index] else {
          base = nil
          continue
        }
        guard let start = base, !chain.startsSegment(index) else {
          base = position
          intended = 0
          carried = 0
          previousResidual = 0
          continue
        }
        intended += sample.intendedScrollDelta
        var residual = position - start + intended + carried
        context.record(abs(residual), threshold: threshold, anchor: "top", sample: index)
        if let incoming = scriptedIncomingResidual(
          &context, index: index, previousResidual: previousResidual, delta: sample.intendedScrollDelta)
        {
          context.record(abs(incoming), threshold: threshold, anchor: "incoming", sample: index)
          carried += incoming - residual
          residual = incoming
        }
        previousResidual = residual
      }
    }

    /// The incoming row's residual on a scripted handoff at `index` (`nil` when `index` is no handoff or
    /// the incoming row has no prior observation).
    private func scriptedIncomingResidual(
      _ context: inout PhaseContext, index: Int, previousResidual: Double, delta: Double
    ) -> Double? {
      let samples = context.phase.samples
      guard index > 0, let new = samples[index].topAnchor, let old = samples[index - 1].topAnchor,
        new.rowID != old.rowID
      else { return nil }
      let previous = samples[index - 1]
      let sample = samples[index]
      let after = new.minY ?? sample.uniqueRow(new.rowID)?.minY
      guard let after, let before = previous.uniqueRow(new.rowID), before.visible else {
        if context.windows[index] || MutationWindows.observedHeightChange(from: previous, to: sample) {
          context.fail(.mutationOverlaps(.handoff), anchor: "incoming", sample: index)
        }
        return nil
      }
      return previousResidual + (after - before.minY) + delta
    }
  }
#endif
