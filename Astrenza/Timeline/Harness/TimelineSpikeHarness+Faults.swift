import QuartzCore
import TimelineSpikeKit
import UIKit

/// Fault injection: the probe must flag an anchor shift that the harness makes on purpose.
extension TimelineSpikeHarness {
  /// Shifts the list's scroll view content (its layer's sublayer transform) for one commit, for the rest
  /// of the seed, or (coverage) in a commit outside the UI update cycle. The probe must see it through
  /// the marker presentation geometry.
  func injectFault(_ fault: SpikeFault) {
    guard let window = probe.window, let viewport,
      let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
    else {
      report.notes.append("fault injection: no list scroll view found")
      return
    }
    let layer = scrollView.layer
    let original = layer.sublayerTransform
    let shifted = CATransform3DTranslate(original, 0, CGFloat(fault.points), 0)
    faultInjected = true
    if fault.tagged { probe.noteLayoutChange(rows: []) }
    let reset = { layer.sublayerTransform = original }
    switch fault.kind {
    case .transient:
      layer.sublayerTransform = shifted
      probe.faultArmed = true
      probe.afterNextSample = reset
    case .permanent:
      layer.sublayerTransform = shifted
      probe.faultArmed = true
      if faultReset == nil { faultReset = reset }
    case .coverage:
      // After this update's sample: shift and commit outside the update cycle; undo in the next update.
      probe.afterNextSample = { [weak self] in
        DispatchQueue.main.async {
          layer.sublayerTransform = shifted
          self?.probe.faultArmed = true
          CATransaction.flush()
          self?.pendingFrameAction = reset
        }
      }
    }
  }

  /// Shifts only the marker of the row the probe will pin at the pending handoff (the top anchor among
  /// the visible rows right now), for the rest of the seed: the handoff must judge the incoming row.
  func injectIncomingFault(_ fault: SpikeFault) {
    guard let window = probe.window, let viewport,
      let incoming = AnchorPicker.topAnchor(
        rows: ProbeGeometry.rowFrames(in: window, viewport: viewport), rulerY: Double(viewport.rulerY),
        bottomY: Double(viewport.maxY)),
      incoming.frame.rowID != probe.pinnedTopID,
      let host = ProbeGeometry.onScreen(incoming.frame.rowID, in: window).first?.marker.superview
    else { return }
    // The marker is hosted by the row (SwiftUI owns its frame and transform): shift it through its
    // host's sublayer transform, which moves the marker alone.
    let layer = host.layer
    let original = layer.sublayerTransform
    layer.sublayerTransform = CATransform3DTranslate(original, 0, CGFloat(fault.points), 0)
    faultInjected = true
    if fault.tagged { probe.noteLayoutChange(rows: []) }
    probe.faultArmed = true
    report.notes.append("incoming fault on \(incoming.frame.rowID.rawValue)")
    let previous = faultReset
    faultReset = {
      previous?()
      layer.sublayerTransform = original
    }
  }
}
