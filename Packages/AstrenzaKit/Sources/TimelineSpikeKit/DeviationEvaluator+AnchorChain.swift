import Foundation

// The probe and its judges run only in Debug builds and tools; a Release app must not carry them (decision 0002).
#if DEBUG
  /// The anchor handoff rule of scroll phases, shared by the probe (which picks the new anchor) and the
  /// evaluator (which validates every handoff), so selection and validation use the same prediction.
  ///
  /// The pinned top anchor is handed over only after it was observed entirely outside the viewport, by
  /// more than `margin`, or was not on screen at all. The handoff happens at the next sample, which pins
  /// the binding top anchor (`AnchorPicker.topAnchor`, rule R6) among the rows visible in that sample. The ruler of
  /// every implementation is the viewport's top.
  ///
  /// It is also handed over at the sample that presents a batch changing the pinned row's height
  /// (`batchSuccessor`). The pinned row is not always the row the container compensates against: once more
  /// than half of it has scrolled past the ruler, R6 names the row below it, and a batch that grows the pinned
  /// row keeps that row in place and moves the pinned one by its growth. Judging the pinned row there would
  /// fail a correct compensation; so that sample pins the row R6 named in the layout before the batch.
  public enum AnchorHandoff {
    /// Points beyond the viewport edge before an observed rect counts as having left it.
    public static let margin = 2.0

    /// The pinned anchor's observation allows a handoff at the next sample.
    public static func allowsHandoff(after observation: AnchorObservation?, viewport: ProbeViewport) -> Bool {
      guard let observation, let minY = observation.minY else { return true }
      return minY + observation.height < viewport.minY - margin || minY > viewport.maxY + margin
    }

    /// The row a handoff sample must pin: the top anchor among its visible rows.
    public static func successor(in sample: ProbeSample, viewport: ProbeViewport) -> TimelineRowID? {
      let visible = sample.rows.filter(\.visible).map { RowFrame(rowID: $0.rowID, minY: $0.minY, height: $0.height) }
      return AnchorPicker.topAnchor(rows: visible, viewport: viewport)?.frame.rowID
    }

    /// The row `sample` must pin when the batch it presents changed the height of the pinned row `pinned`: the
    /// top anchor of the layout before the batch, the visible rows of `previous`. The evidence is the batch
    /// itself: `sample` presents a batch (`batchApplied`, logged: an unlogged flag reads as a batch for the late
    /// pan rule, never as evidence here) that changed layout (`heightChangeApplied`) and tags
    /// `pinned` (`changedRows`, which also holds inserts, removals and rows measured at an unchanged height),
    /// `pinned` is still in the store, and it is seen once in both samples at heights that differ. `nil` without
    /// that evidence (a removed row is handed over as above), or when R6 named the pinned row itself.
    public static func batchSuccessor(
      of pinned: TimelineRowID, previous: ProbeSample, sample: ProbeSample, viewport: ProbeViewport
    ) -> TimelineRowID? {
      guard sample.batchApplied, sample.batchLogged, sample.heightChangeApplied, sample.changedRows.contains(pinned),
        sample.order(of: pinned) != nil, let before = previous.uniqueRow(pinned),
        let after = sample.uniqueRow(pinned), abs(after.height - before.height) > MutationWindows.heightTolerance,
        let next = successor(in: previous, viewport: viewport), next != pinned
      else { return nil }
      return next
    }
  }

  /// The motion of the held content across a whole scroll phase, continuous across anchor handoffs.
  ///
  /// Each step from sample `i - 1` to `i` is measured on the anchor pinned at `i - 1`: directly when it is
  /// observed in both samples, otherwise through a bridge row observed once in both samples and proven
  /// rigid with that anchor in sample `i` (same store distance in both samples, no height change between
  /// them, and the sample outside every mutation window, where a batch could replace rows at an equal store
  /// distance). A step without either is not measured: the chain breaks (`Link.broken`), which makes the
  /// phase inconclusive, and a new segment starts at the new anchor.
  ///
  /// On a handoff the incoming row (the new anchor, the row the user reads from now on) is judged too when
  /// it was visible in the previous sample and is observed in both: its step must match the measured step
  /// within the threshold. On a mutation-affected handoff the two references may legitimately differ (a row
  /// between them changed), so a disagreement, or a missing incoming reference, makes the phase
  /// inconclusive instead.
  ///
  /// A handoff at a batch that changed the old anchor's height (`AnchorHandoff.batchSuccessor`) is measured
  /// on the new anchor itself, observed in both samples: the batch moved the old anchor by its growth, and
  /// the new one is the row the container kept in place. It needs no independent reference, so the batch's
  /// mutation window does not make it inconclusive (`batchHandoffs`). The old anchor, which survives the batch
  /// and is seen in both samples, is judged too: where the batch left it is provable when the rows between it
  /// and the new anchor are rigid (the same store distance in both samples, none of them changed), and then the
  /// gap between the two must not change. Without that proof the handoff is inconclusive.
  struct AnchorChain {
    enum Link: Equatable {
      /// First position of a segment (phase start, or after a break).
      case start
      case anchor
      case bridge(TimelineRowID)
      /// The step could not be measured; a new segment starts here.
      case broken
    }

    /// Chain position per sample (`nil` when the sample has no usable position).
    var positions: [Double?]
    var links: [Link]
    /// Samples at which the pinned anchor changed: each judged through a bridge row or the old anchor, or on
    /// the new anchor at a batch that changed the old one's height (`batchHandoffs`).
    var handoffs: [Int] = []
    /// The handoffs at a batch that changed the old anchor's height, measured on the new anchor.
    var batchHandoffs: [Int] = []
    /// The handoffs the rule does not allow (`ProbeFailureReason.illegalRepick`).
    var illegalHandoffs: [Int] = []
    /// Height of the pinned anchor per sample (0 when not observed).
    var heights: [Double]

    /// Whether `index` starts a segment.
    func startsSegment(_ index: Int) -> Bool {
      links[index] == .start || links[index] == .broken
    }
  }

  extension DeviationEvaluator {
    /// Builds the chain of a scroll phase and reports handoff and presence failures on the way. Without
    /// `judgesIncoming` the incoming row of a handoff outside a mutation window is not judged against the chain's
    /// step: a fling judges it against every row seen in both samples instead (`judgeRelativeMotion`).
    func buildChain(_ context: inout PhaseContext, judgesIncoming: Bool = true) -> AnchorChain {
      let windows = context.windows
      let samples = context.phase.samples
      var chain = AnchorChain(
        positions: Array(repeating: nil, count: samples.count), links: Array(repeating: .broken, count: samples.count),
        heights: Array(repeating: 0, count: samples.count))
      var position: Double?
      for index in samples.indices {
        let sample = samples[index]
        guard let current = sample.topAnchor else {
          context.fail(.missingAnchor, anchor: "top", sample: index)
          position = nil
          continue
        }
        if current.minY != nil && current.height <= 0 {
          context.fail(.zeroSizedAnchor, anchor: "top", sample: index)
        }
        chain.heights[index] = current.minY == nil ? 0 : current.height
        guard index > 0, let last = position, let old = samples[index - 1].topAnchor else {
          position = current.minY
          chain.positions[index] = position
          chain.links[index] = position == nil ? .broken : .start
          continue
        }
        let previous = samples[index - 1]
        let atBatch = judgeHandoff(&context, chain: &chain, from: old, to: current, index: index)
        let measured =
          atBatch
          ? motion(ofIncoming: current, from: previous)
          : motion(of: old.rowID, from: previous, to: sample, bridges: !windows[index])
        if measured == nil { context.fail(.handoffWithoutBridge, anchor: "top", sample: index) }
        guard let step = measured,
          atBatch || current.rowID == old.rowID
            || checkIncoming(&context, new: current.rowID, step: step.motion, index: index, judged: judgesIncoming)
        else {
          // Not measured: a new segment starts at the new anchor (the phase is inconclusive).
          position = current.minY
          chain.positions[index] = position
          chain.links[index] = .broken
          continue
        }
        if atBatch {
          checkOutgoing(&context, old: old.rowID, new: current.rowID, index: index)
        } else {
          checkVanished(&context, old: old, sample: sample, motion: step.motion, index: index)
        }
        position = last + step.motion
        chain.positions[index] = position
        chain.links[index] = step.link
      }
      return chain
    }

    /// A change of the pinned anchor at `index`: recorded, and an illegal repick unless the rule allows it.
    /// Returns whether it is a handoff at a batch (`AnchorHandoff.batchSuccessor`).
    private func judgeHandoff(
      _ context: inout PhaseContext, chain: inout AnchorChain, from old: AnchorObservation,
      to current: AnchorObservation,
      index: Int
    ) -> Bool {
      guard current.rowID != old.rowID else { return false }
      let viewport = context.phase.viewport
      let previous = context.phase.samples[index - 1]
      let sample = context.phase.samples[index]
      chain.handoffs.append(index)
      let atBatch =
        AnchorHandoff.batchSuccessor(of: old.rowID, previous: previous, sample: sample, viewport: viewport)
        == current.rowID
      if atBatch {
        chain.batchHandoffs.append(index)
      } else if !AnchorHandoff.allowsHandoff(after: old, viewport: viewport)
        || AnchorHandoff.successor(in: sample, viewport: viewport) != current.rowID
      {
        chain.illegalHandoffs.append(index)
        context.fail(.illegalRepick, anchor: "top", sample: index)
      }
      return atBatch
    }

    /// The old anchor at a handoff at a batch (`AnchorChain`): seen once in both samples (the handoff's
    /// evidence), its gap to the new anchor must not change when the rows between them are rigid; otherwise the
    /// handoff cannot be judged against it (inconclusive).
    private func checkOutgoing(_ context: inout PhaseContext, old: TimelineRowID, new: TimelineRowID, index: Int) {
      let previous = context.phase.samples[index - 1]
      let sample = context.phase.samples[index]
      guard let oldBefore = previous.uniqueRow(old), let oldAfter = sample.uniqueRow(old),
        let newBefore = previous.uniqueRow(new), let newAfter = sample.uniqueRow(new),
        let oldOrder = sample.order(of: old), let newOrder = sample.order(of: new),
        let oldOrderBefore = previous.order(of: old), let newOrderBefore = previous.order(of: new),
        newOrder - oldOrder == newOrderBefore - oldOrderBefore, newOrder != oldOrder,
        !sample.changedOrders.contains(where: { $0 > min(oldOrder, newOrder) && $0 < max(oldOrder, newOrder) })
      else {
        context.fail(.mutationOverlaps(.handoff), anchor: "outgoing", sample: index)
        return
      }
      func gap(_ old: RowObservation, _ new: RowObservation) -> Double {
        oldOrder < newOrder ? new.minY - (old.minY + old.height) : old.minY - (new.minY + new.height)
      }
      context.record(
        abs(gap(oldAfter, newAfter) - gap(oldBefore, newBefore)), threshold: threshold, anchor: "outgoing",
        sample: index)
    }

    /// Motion of the anchor pinned at a batch handoff (`incoming`), from its observation in `previous`.
    private func motion(
      ofIncoming incoming: AnchorObservation, from previous: ProbeSample
    ) -> (motion: Double, link: AnchorChain.Link)? {
      guard let after = incoming.minY, let before = previous.uniqueRow(incoming.rowID) else { return nil }
      return (after - before.minY, .anchor)
    }

    /// Motion from `previous` to `sample` of the content held by `rowID` (the anchor pinned at `previous`).
    /// `bridges: false` measures the anchor itself only.
    func motion(
      of rowID: TimelineRowID, from previous: ProbeSample, to sample: ProbeSample, bridges: Bool = true
    ) -> (motion: Double, link: AnchorChain.Link)? {
      let before = previous.topAnchor?.rowID == rowID ? previous.topAnchor?.minY : nil
      let after = sample.topAnchor?.rowID == rowID ? sample.topAnchor?.minY : sample.uniqueRow(rowID)?.minY
      if let before, let after { return (after - before, .anchor) }
      guard bridges, let anchorBefore = previous.order(of: rowID), let anchorAfter = sample.order(of: rowID) else {
        return nil
      }
      struct Bridge {
        let distance: Int
        let motion: Double
        let id: TimelineRowID
      }
      var best: Bridge?
      for row in sample.rows where row.rowID != rowID {
        guard let rowAfter = sample.uniqueRow(row.rowID), let rowBefore = previous.uniqueRow(row.rowID),
          let orderAfter = rowAfter.order, let orderBefore = rowBefore.order,
          orderAfter - anchorAfter == orderBefore - anchorBefore, orderAfter != anchorAfter
        else { continue }
        // Rows whose height change moves the bridge relative to the anchor: from the upper of the two
        // (inclusive) to the lower (exclusive).
        let span = orderAfter > anchorAfter ? anchorAfter..<orderAfter : orderAfter..<anchorAfter
        guard !sample.changedOrders.contains(where: span.contains) else { continue }
        let distance = abs(orderAfter - anchorAfter)
        if best.map({ distance < $0.distance }) ?? true {
          best = Bridge(distance: distance, motion: rowAfter.minY - rowBefore.minY, id: row.rowID)
        }
      }
      return best.map { ($0.motion, .bridge($0.id)) }
    }

    /// The incoming row of a handoff at `index` (see `AnchorChain`); outside a mutation window recorded only when
    /// `judged`. Returns `false` when the handoff cannot be judged (reported as inconclusive here).
    private func checkIncoming(
      _ context: inout PhaseContext, new: TimelineRowID, step: Double, index: Int, judged: Bool
    ) -> Bool {
      let windows = context.windows
      let samples = context.phase.samples
      let previous = samples[index - 1]
      let sample = samples[index]
      let after = sample.topAnchor?.rowID == new ? sample.topAnchor?.minY : sample.uniqueRow(new)?.minY
      let before = previous.uniqueRow(new)
      guard let after, let before, before.visible else {
        if windows[index] {
          context.fail(.mutationOverlaps(.handoff), anchor: "incoming", sample: index)
          return false
        }
        return true
      }
      let disagreement = abs((after - before.minY) - step)
      if windows[index] {
        guard disagreement <= threshold else {
          context.fail(.mutationOverlaps(.handoff), anchor: "incoming", sample: index)
          return false
        }
        return true
      }
      if judged { context.record(disagreement, threshold: threshold, anchor: "incoming", sample: index) }
      return true
    }

    /// The old anchor is no longer on screen although the measured motion puts it inside the viewport by
    /// more than the threshold: it vanished from where it should be visible.
    private func checkVanished(
      _ context: inout PhaseContext, old: AnchorObservation, sample: ProbeSample, motion: Double, index: Int
    ) {
      guard let before = old.minY else { return }
      let stillShown =
        sample.topAnchor?.rowID == old.rowID ? sample.topAnchor?.minY != nil : sample.observation(of: old.rowID) != nil
      guard !stillShown else { return }
      let viewport = context.phase.viewport
      let implied = before + motion
      let overlap = min(implied + old.height, viewport.maxY) - max(implied, viewport.minY)
      if overlap > threshold {
        context.fail(.observedExitWhilePredictedVisible, anchor: "top", sample: index)
      }
    }
  }
#endif
