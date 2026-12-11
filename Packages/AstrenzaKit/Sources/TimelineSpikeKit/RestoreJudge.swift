import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// Relaunch restore (`DeviationEvaluator`).
  extension DeviationEvaluator {
    // MARK: Relaunch restore

    /// A blank or hidden timeline (no row visible in the viewport) may show first. The first sample that
    /// presents any timeline content must show the saved row at the saved position (within the
    /// threshold); from there on the saved row must stay there.
    /// With a saved offset (`ProbePhaseRecord.savedAnchorOffset`) every sample is judged against its own
    /// ruler plus that offset and its own visible region (the anchor contract is relative to the active
    /// ruler); a sample shown before the list reported its ruler is inconclusive (`restoreRulerUnknown`).
    func evaluateRestore(_ context: inout PhaseContext) {
      guard context.phase.savedAnchorMinY != nil || context.phase.savedAnchorOffset != nil else {
        context.fail(.anchorNeverAppeared, anchor: "top", sample: nil)
        return
      }
      var presented = false
      for (index, sample) in context.phase.samples.enumerated() {
        let viewport = sample.listViewport ?? context.phase.viewport
        let observation = sample.topAnchor
        if !presented {
          let shown = observation.flatMap { $0.minY != nil && $0.height > 0 ? $0 : nil }
          guard sample.rows.contains(where: \.visible) || shown?.isVisible(in: viewport) == true else { continue }
          presented = true
          guard judgeFirstRestored(&context, shown: shown, sample: sample, index: index, viewport: viewport) else {
            return
          }
          continue
        }
        guard let minY = present(observation, &context, label: "top", sample: index) else { continue }
        if observation?.isVisible(in: viewport) == false {
          context.fail(.anchorLeftViewport, anchor: "top", sample: index)
        }
        guard let saved = savedRestorePosition(&context, sample: sample, index: index) else { continue }
        context.record(abs(minY - saved), threshold: threshold, anchor: "top", sample: index)
      }
      if !presented { context.fail(.anchorNeverAppeared, anchor: "top", sample: nil) }
    }

    /// The first sample that presents timeline content must show the saved row (visible after clipping, not
    /// merely positioned there) at the saved position. Returns `false` when it showed other content.
    private func judgeFirstRestored(
      _ context: inout PhaseContext, shown: AnchorObservation?, sample: ProbeSample, index: Int, viewport: ProbeViewport
    ) -> Bool {
      guard let shown, let minY = shown.minY, shown.isVisible(in: viewport) else {
        context.fail(.restoreShowedOtherContentFirst, anchor: "top", sample: index)
        return false
      }
      guard let saved = savedRestorePosition(&context, sample: sample, index: index) else { return true }
      let deviation = abs(minY - saved)
      if deviation > threshold {
        context.fail(.restoreAppearedAtWrongPosition(points: deviation), anchor: "top", sample: index)
      }
      context.record(deviation, threshold: threshold, anchor: "top", sample: index)
      return true
    }

    /// Where the saved row belongs in `sample`: its contemporaneous ruler plus the saved offset, or (records
    /// without an offset) the saved absolute position.
    private func savedRestorePosition(_ context: inout PhaseContext, sample: ProbeSample, index: Int) -> Double? {
      guard let offset = context.phase.savedAnchorOffset else { return context.phase.savedAnchorMinY }
      guard let ruler = sample.rulerY else {
        context.fail(.restoreRulerUnknown, anchor: "top", sample: index)
        return nil
      }
      return ruler + offset
    }
  }
#endif
