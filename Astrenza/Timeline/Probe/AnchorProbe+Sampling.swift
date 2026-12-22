import QuartzCore
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Sampling of one commit: the pinned anchors, the rows on screen, and the changes tagged on the commit.
extension AnchorProbe {
  func takeSample(in window: UIWindow, outOfCycle: Bool) {
    guard var phase else { return }
    defer { self.phase = phase }
    phase.diagnostics.callbacks += 1
    let kind = phase.spec.kind
    let viewport = phase.spec.viewport
    // The secondary anchor is picked with the top anchor, and on the first sample when the top anchor
    // was pinned up front (gap load).
    let picksSecondary = phase.topID == nil || phase.samples.isEmpty
    if phase.samples.isEmpty {
      // Carry-in: a batch tagged on a commit before the phase may still present in its first commits.
      phase.commitsSinceChangeBeforeStart = commitsSinceLayoutChange
      phase.lastBatchFrameBeforeStart = lastBatchFrame
    }
    // A backstop commit carries the changes of its update like any other sample.
    let changes = consumePending()
    let rows = ProbeGeometry.rowObservations(in: window, viewport: viewport, order: rowOrder)
    // What this commit presents, as the batch handoff reads it (`AnchorHandoff.batchSuccessor`).
    let presented = ProbeSample(
      timestamp: updateTimestamp, topAnchor: nil, heightChangeApplied: changes.layoutChanged, rows: rows,
      changedRows: changes.rows, batchApplied: changes.batchApplied)
    pinTopAnchor(&phase, in: window, outOfCycle: outOfCycle, presented: presented)
    if picksSecondary && phase.spec.checksSecondaryAnchor && phase.secondaryID == nil {
      pickSecondary(&phase, in: window)
    }
    let top = phase.topID.map {
      ProbeGeometry.observe($0, in: window, viewport: viewport, reference: phase.lastTopY)
    }
    if kind.allowsRepick, let top, AnchorHandoff.allowsHandoff(after: top, viewport: viewport.probeViewport) {
      phase.handoffPending = true
    }
    let secondary = phase.secondaryID.map {
      ProbeGeometry.observe($0, in: window, viewport: viewport, reference: phase.lastSecondaryY)
    }

    let changedOrders = changes.rows.compactMap(rowOrder)
    let anchorOrders = phase.pinnedIDs.compactMap { id in rowOrder(id).map { RowOrder(rowID: id, order: $0) } }
    if faultArmed {
      faultArmed = false
      phase.diagnostics.faultSampleIndex = phase.samples.count
    }
    recordDiagnostics(&phase, top: top, in: window)
    noteContentFollow(&phase, top: top)
    remember(&phase, top: top, secondary: secondary)
    var sample = ProbeSample(
      timestamp: updateTimestamp, topAnchor: top, secondaryAnchor: secondary,
      intendedScrollDelta: changes.intendedDelta, fingerY: finger.fingerY.map(Double.init),
      heightChangeApplied: changes.layoutChanged, frame: updateIndex, outOfCycle: outOfCycle,
      touching: finger.isTouching, rows: rows, changedRows: changes.rows, changedOrders: changedOrders,
      anchorOrders: anchorOrders, appliedRequests: changes.requests, batchApplied: changes.batchApplied)
    let area = kind == .relaunchRestore ? listViewport?() : phase.spec.listArea?()
    if let list = area, list.maxY > list.minY {
      // The restore is judged against the list's contemporaneous ruler and visible region, and a tap token's fill
      // against a change of them.
      sample.rulerY = Double(list.rulerY)
      sample.listViewport = list.probeViewport
    }
    phase.samples.append(sample)
  }

  /// Drag and fling: records the sample in which the content first followed the finger after the pan
  /// began (moved from the first sample's position on the same row).
  private func noteContentFollow(_ phase: inout ActivePhase, top: AnchorObservation?) {
    guard phase.contentFollowedAtSample == nil, phase.gesture?.panBegan == true, let top, let y = top.minY,
      let first = phase.samples.first?.topAnchor, first.rowID == top.rowID, let start = first.minY,
      abs(y - start) > Self.contentFollowTolerance
    else { return }
    phase.contentFollowedAtSample = phase.samples.count
  }

  /// Keeps the anchors' latest positions (references for duplicates, the motion for handoff prediction).
  private func remember(_ phase: inout ActivePhase, top: AnchorObservation?, secondary: AnchorObservation?) {
    if let y = top?.minY, let last = phase.lastTopY, phase.lastTopID == top?.rowID {
      phase.lastTopMotion = y - last
    } else {
      phase.lastTopMotion = nil
    }
    phase.lastTopHeight = top?.height ?? phase.lastTopHeight
    phase.lastTopY = top?.minY ?? phase.lastTopY
    phase.lastTopID = top?.rowID
    phase.lastSecondaryY = secondary?.minY ?? phase.lastSecondaryY
  }

  /// The pinned top anchor was observed outside the viewport (or off screen) at the previous sample:
  /// pin the current top anchor. The evaluator judges this frame through a bridge row.
  private func handOver(_ phase: inout ActivePhase, in window: UIWindow) {
    phase.handoffPending = false
    let viewport = phase.spec.viewport
    guard
      let picked = AnchorPicker.topAnchor(
        rows: ProbeGeometry.rowFrames(in: window, viewport: viewport), rulerY: Double(viewport.rulerY),
        bottomY: Double(viewport.maxY)),
      picked.frame.rowID != phase.topID
    else { return }
    phase.topID = picked.frame.rowID
    phase.pinnedIDs.append(picked.frame.rowID)
    phase.lastTopY = picked.frame.minY
    phase.diagnostics.repicks += 1
  }

  /// Pins the top anchor on the first sample, hands it over after it left the viewport, or follows a batch
  /// that changed its height (scroll phases only).
  private func pinTopAnchor(_ phase: inout ActivePhase, in window: UIWindow, outOfCycle: Bool, presented: ProbeSample) {
    if phase.topID == nil {
      pick(&phase, in: window)
    } else if phase.handoffPending && !outOfCycle && phase.spec.kind.allowsRepick {
      handOver(&phase, in: window)
    } else if phase.spec.kind.allowsRepick {
      followBatch(&phase, presented: presented)
    }
  }

  /// The batch this commit presents changed the pinned top anchor's height while R6 named another row: the
  /// container kept that row in place, so it is pinned from this sample on (`AnchorHandoff.batchSuccessor`).
  /// The previous sample shows the layout the container picked it from.
  private func followBatch(_ phase: inout ActivePhase, presented: ProbeSample) {
    guard let pinned = phase.topID, let previous = phase.samples.last,
      let next = AnchorHandoff.batchSuccessor(
        of: pinned, previous: previous, sample: presented, viewport: phase.spec.viewport.probeViewport)
    else { return }
    phase.topID = next
    phase.pinnedIDs.append(next)
    phase.lastTopY = previous.uniqueRow(next)?.minY ?? phase.lastTopY
    phase.diagnostics.repicks += 1
  }

  private func pick(_ phase: inout ActivePhase, in window: UIWindow) {
    let viewport = phase.spec.viewport
    let rows = ProbeGeometry.rowFrames(in: window, viewport: viewport)
    if let picked = AnchorPicker.topAnchor(rows: rows, rulerY: Double(viewport.rulerY), bottomY: Double(viewport.maxY))
    {
      phase.topID = picked.frame.rowID
      phase.pinnedIDs.append(picked.frame.rowID)
      phase.lastTopY = picked.frame.minY
    }
  }

  private func pickSecondary(_ phase: inout ActivePhase, in window: UIWindow) {
    let viewport = phase.spec.viewport
    guard
      let secondary = AnchorPicker.secondaryAnchor(
        rows: ProbeGeometry.rowFrames(in: window, viewport: viewport), viewport: viewport.probeViewport,
        excluding: phase.topID)
    else { return }
    phase.secondaryID = secondary.rowID
    phase.lastSecondaryY = secondary.minY
  }
}

/// The top anchor picked with the binding rule at one moment.
struct ProbeTopAnchor {
  let rowID: TimelineRowID
  /// Row top minus the ruler.
  let offset: Double
  let minY: Double
}

extension AnchorProbe {
  /// The top anchor right now, picked with the binding rule (for checkpoints and setup checks).
  func currentTopAnchor(viewport: TimelineViewport) -> ProbeTopAnchor? {
    guard let window,
      let picked = AnchorPicker.topAnchor(
        rows: ProbeGeometry.rowFrames(in: window, viewport: viewport), rulerY: Double(viewport.rulerY),
        bottomY: Double(viewport.maxY))
    else { return nil }
    return ProbeTopAnchor(rowID: picked.frame.rowID, offset: picked.offset, minY: picked.frame.minY)
  }

  func recordDiagnostics(_ phase: inout ActivePhase, top: AnchorObservation?, in window: UIWindow) {
    guard let top, let minY = top.minY else { return }
    if let last = phase.lastTopY, phase.lastTopID == top.rowID, abs(minY - last) > Self.motionThreshold {
      lastMotionTimestamp = frameTimestamp
    }
    if let marker = ProbeGeometry.shownMarkers(for: top.rowID, in: window).first {
      let model = Double(ProbeGeometry.modelFrame(of: marker, in: window).minY)
      phase.diagnostics.maxPresentationModelGap = max(phase.diagnostics.maxPresentationModelGap, abs(model - minY))
    }
  }
}

extension ProbePhaseRecord {
  /// The phase required a secondary anchor and none could be pinned: every sample records it as missing.
  func withMissingSecondary() -> ProbePhaseRecord {
    let missing = AnchorObservation.missing(TimelineRowID("secondary-unavailable"))
    var samples = self.samples
    for index in samples.indices {
      let sample = samples[index]
      samples[index] = ProbeSample(
        timestamp: sample.timestamp, topAnchor: sample.topAnchor, secondaryAnchor: missing,
        intendedScrollDelta: sample.intendedScrollDelta, fingerY: sample.fingerY,
        heightChangeApplied: sample.heightChangeApplied, frame: sample.frame, outOfCycle: sample.outOfCycle,
        touching: sample.touching, rows: sample.rows, changedRows: sample.changedRows,
        changedOrders: sample.changedOrders, anchorOrders: sample.anchorOrders,
        appliedRequests: sample.appliedRequests, rulerY: sample.rulerY, listViewport: sample.listViewport,
        batchApplied: sample.batchApplied)
    }
    var copy = ProbePhaseRecord(
      stepIndex: stepIndex, kind: kind, checksSecondaryAnchor: true, viewport: viewport,
      expectedFrames: expectedFrames, coveredFrames: coveredFrames, samples: samples,
      savedAnchorMinY: savedAnchorMinY, decayPerMillisecond: decayPerMillisecond,
      framesWithoutSample: framesWithoutSample, gesture: gesture, liftIndex: liftIndex,
      commitsSinceChangeBeforeStart: commitsSinceChangeBeforeStart, preTouchSample: preTouchSample)
    copy.savedAnchorOffset = savedAnchorOffset
    copy.lastBatchFrameBeforeStart = lastBatchFrameBeforeStart
    return copy
  }
}
