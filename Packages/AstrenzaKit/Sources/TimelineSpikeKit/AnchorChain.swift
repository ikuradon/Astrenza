import Foundation

/// The anchor handoff rule of scroll phases, shared by the probe (which picks the new anchor) and the
/// evaluator (which validates every handoff), so selection and validation use the same prediction.
///
/// The pinned top anchor is handed over only after it was observed entirely outside the viewport, by
/// more than `margin`, or was not on screen at all. The handoff happens at the next sample, which pins
/// the binding top anchor (`AnchorPicker.topAnchor`) among the rows visible in that sample. The ruler of
/// every implementation is the viewport's top.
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
    return AnchorPicker.topAnchor(rows: visible, rulerY: viewport.minY)?.frame.rowID
  }
}

/// The motion of the held content across a whole scroll phase, continuous across anchor handoffs.
///
/// Each step from sample `i - 1` to `i` is measured on the anchor pinned at `i - 1`: directly when it is
/// observed in both samples, otherwise through a bridge row observed once in both samples and proven
/// rigid with that anchor in sample `i` (same store distance in both samples, no height change between
/// them). A step without either is not measured: the chain breaks (`Link.broken`), which makes the phase
/// inconclusive, and a new segment starts at the new anchor.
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
  /// Samples at which the pinned anchor changed (each judged through a bridge row or the old anchor).
  var handoffs: [Int] = []
  /// Height of the pinned anchor per sample (0 when not observed).
  var heights: [Double]

  /// Whether `index` starts a segment.
  func startsSegment(_ index: Int) -> Bool {
    links[index] == .start || links[index] == .broken
  }
}

extension DeviationEvaluator {
  /// Builds the chain of a scroll phase and reports handoff and presence failures on the way.
  func buildChain(_ context: inout PhaseContext) -> AnchorChain {
    let samples = context.phase.samples
    let viewport = context.phase.viewport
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
      if current.rowID != old.rowID {
        chain.handoffs.append(index)
        if !AnchorHandoff.allowsHandoff(after: old, viewport: viewport)
          || AnchorHandoff.successor(in: sample, viewport: viewport) != current.rowID
        {
          context.fail(.illegalRepick, anchor: "top", sample: index)
        }
      }
      guard let step = motion(of: old.rowID, from: previous, to: sample) else {
        context.fail(.handoffWithoutBridge, anchor: "top", sample: index)
        position = current.minY
        chain.positions[index] = position
        chain.links[index] = .broken
        continue
      }
      checkVanished(&context, old: old, sample: sample, motion: step.motion, index: index)
      position = last + step.motion
      chain.positions[index] = position
      chain.links[index] = step.link
    }
    return chain
  }

  /// Motion from `previous` to `sample` of the content held by `rowID` (the anchor pinned at `previous`).
  func motion(
    of rowID: TimelineRowID, from previous: ProbeSample, to sample: ProbeSample
  ) -> (motion: Double, link: AnchorChain.Link)? {
    let before = previous.topAnchor?.rowID == rowID ? previous.topAnchor?.minY : nil
    let after = sample.topAnchor?.rowID == rowID ? sample.topAnchor?.minY : sample.uniqueRow(rowID)?.minY
    if let before, let after { return (after - before, .anchor) }
    guard let anchorBefore = previous.order(of: rowID), let anchorAfter = sample.order(of: rowID) else { return nil }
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
