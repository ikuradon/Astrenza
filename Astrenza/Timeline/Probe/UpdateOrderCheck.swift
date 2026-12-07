import QuartzCore
import UIKit

/// `kCFRunLoopBeforeWaiting` observer order of the probe's backstop observer: after Core Animation's
/// nominal commit observer (2_000_000).
enum ProbeRunLoopOrder {
  static let backstop: CFIndex = 2_000_001
}

/// Result of the empirical check that every sample sees exactly the commit of its UI update. Changes to
/// 1x1 transparent witness layers, made on every frame of the whole run (scroll phases included):
/// - frame: a change made in the probe's display-link callback must be committed when the post-commit
///   sample (`UIUpdateActionPhase.afterCATransactionCommit`) runs;
/// - next: a change made right after a sample must not be committed before that sample and must be
///   committed at the next UI update's post-commit sample;
/// - outOfCycle: such a change was committed before the next UI update (a commit outside the UI update
///   cycle, for example `CATransaction.flush()`). The backstop observer samples those commits too, so
///   they are reported, not hidden.
struct ObserverOrderReport: Codable, Sendable {
  var sampling = "UIUpdateLink.afterCATransactionCommit + beforeWaiting backstop"
  var frameChecks = 0
  var frameCommittedAtSample = 0
  var nextChecks = 0
  var nextCommittedAtNextUpdate = 0
  var outOfCycleCommits = 0
  /// The same checks while a scroll phase (scripted scroll, drag, fling) was measured.
  var scrollFrameChecks = 0
  var scrollFrameCommittedAtSample = 0
  var scrollNextChecks = 0
  var scrollNextCommittedAtNextUpdate = 0
  /// Display-link callbacks without a post-commit UI update callback after them (whole run).
  var displayFramesWithoutUpdate = 0

  var samplingAfterCommitVerified: Bool {
    frameChecks > 0 && frameCommittedAtSample == frameChecks && nextChecks > 0
      && nextCommittedAtNextUpdate == nextChecks && scrollFrameCommittedAtSample == scrollFrameChecks
      && scrollNextCommittedAtNextUpdate == scrollNextChecks
  }

  /// Order also verified while scrolling (at least one scroll frame checked).
  var verifiedDuringScroll: Bool { samplingAfterCommitVerified && scrollFrameChecks > 0 && scrollNextChecks > 0 }

  private enum CodingKeys: String, CodingKey {
    case sampling, frameChecks, frameCommittedAtSample, nextChecks, nextCommittedAtNextUpdate, outOfCycleCommits
    case scrollFrameChecks, scrollFrameCommittedAtSample, scrollNextChecks, scrollNextCommittedAtNextUpdate
    case displayFramesWithoutUpdate, samplingAfterCommitVerified, verifiedDuringScroll
  }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    sampling = try container.decode(String.self, forKey: .sampling)
    frameChecks = try container.decode(Int.self, forKey: .frameChecks)
    frameCommittedAtSample = try container.decode(Int.self, forKey: .frameCommittedAtSample)
    nextChecks = try container.decode(Int.self, forKey: .nextChecks)
    nextCommittedAtNextUpdate = try container.decode(Int.self, forKey: .nextCommittedAtNextUpdate)
    outOfCycleCommits = try container.decode(Int.self, forKey: .outOfCycleCommits)
    scrollFrameChecks = try container.decode(Int.self, forKey: .scrollFrameChecks)
    scrollFrameCommittedAtSample = try container.decode(Int.self, forKey: .scrollFrameCommittedAtSample)
    scrollNextChecks = try container.decode(Int.self, forKey: .scrollNextChecks)
    scrollNextCommittedAtNextUpdate = try container.decode(Int.self, forKey: .scrollNextCommittedAtNextUpdate)
    displayFramesWithoutUpdate = try container.decode(Int.self, forKey: .displayFramesWithoutUpdate)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(sampling, forKey: .sampling)
    try container.encode(frameChecks, forKey: .frameChecks)
    try container.encode(frameCommittedAtSample, forKey: .frameCommittedAtSample)
    try container.encode(nextChecks, forKey: .nextChecks)
    try container.encode(nextCommittedAtNextUpdate, forKey: .nextCommittedAtNextUpdate)
    try container.encode(outOfCycleCommits, forKey: .outOfCycleCommits)
    try container.encode(scrollFrameChecks, forKey: .scrollFrameChecks)
    try container.encode(scrollFrameCommittedAtSample, forKey: .scrollFrameCommittedAtSample)
    try container.encode(scrollNextChecks, forKey: .scrollNextChecks)
    try container.encode(scrollNextCommittedAtNextUpdate, forKey: .scrollNextCommittedAtNextUpdate)
    try container.encode(displayFramesWithoutUpdate, forKey: .displayFramesWithoutUpdate)
    try container.encode(samplingAfterCommitVerified, forKey: .samplingAfterCommitVerified)
    try container.encode(verifiedDuringScroll, forKey: .verifiedDuringScroll)
  }
}

/// Runs the empirical order check next to the probe's sampling (see `ObserverOrderReport`).
@MainActor
final class UpdateOrderCheck {
  private(set) var report = ObserverOrderReport()
  private let frameLayer = CALayer()
  private let nextLayer = CALayer()
  private var framePending = false
  private var nextPending = false
  private var frameCount = 0

  func install(on window: UIWindow) {
    for layer in [frameLayer, nextLayer] {
      layer.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
      layer.opacity = 0
      layer.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull()]
      window.layer.addSublayer(layer)
    }
  }

  func remove() {
    for layer in [frameLayer, nextLayer] { layer.removeFromSuperlayer() }
  }

  /// Display-link callback: change a layer that this update's post-commit sample must see.
  func frameFired() {
    frameCount += 1
    frameLayer.position = CGPoint(x: CGFloat(frameCount % 997) + 0.5, y: 0.5)
    framePending = true
  }

  func noteDisplayFrameWithoutUpdate() {
    report.displayFramesWithoutUpdate += 1
  }

  /// Post-commit callback, before the sample is taken.
  func postCommit(scrolling: Bool) {
    if framePending {
      framePending = false
      let committed = Self.isCommitted(frameLayer)
      report.frameChecks += 1
      if committed { report.frameCommittedAtSample += 1 }
      if scrolling {
        report.scrollFrameChecks += 1
        if committed { report.scrollFrameCommittedAtSample += 1 }
      }
    }
    if nextPending {
      nextPending = false
      let committed = Self.isCommitted(nextLayer)
      report.nextChecks += 1
      if committed { report.nextCommittedAtNextUpdate += 1 }
      if scrolling {
        report.scrollNextChecks += 1
        if committed { report.scrollNextCommittedAtNextUpdate += 1 }
      }
    }
  }

  /// Post-commit callback, after the sample: change a layer that only the next UI update may commit.
  func sampleWasTaken() {
    nextLayer.position = Self.toggled(nextLayer.position)
    nextPending = true
  }

  /// Backstop observer (between UI updates): a change made after the last sample is already committed.
  /// Returns `true` once per out-of-cycle commit seen.
  func checkOutOfCycleCommit() -> Bool {
    guard nextPending, Self.isCommitted(nextLayer) else { return false }
    report.outOfCycleCommits += 1
    // Count it once; the next UI update still checks the layer.
    nextPending = false
    return true
  }

  private static func isCommitted(_ layer: CALayer) -> Bool {
    guard let presented = layer.presentation() else { return false }
    return presented.position == layer.position
  }

  private static func toggled(_ position: CGPoint) -> CGPoint {
    CGPoint(x: position.x == 0.5 ? 1.5 : 0.5, y: 0.5)
  }
}
