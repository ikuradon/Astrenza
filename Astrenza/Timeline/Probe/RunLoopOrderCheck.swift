import QuartzCore
import UIKit

/// `kCFRunLoopBeforeWaiting` observer orders used by the probe.
enum ProbeRunLoopOrder {
  /// Nominal order of Core Animation's transaction commit observer.
  static let coreAnimationCommit: CFIndex = 2_000_000
  /// The probe samples here: after the nominal commit observer.
  static let sample: CFIndex = 2_000_001
  static let witness: CFIndex = 1_000_000
  static let preCommit: CFIndex = 1_999_999
  static let tail: CFIndex = CFIndex.max - 1
}

/// Result of the empirical run-loop observer order check (layer changes seen or not seen in the
/// presentation layer at different points of a run-loop turn):
/// - frame: a change made in the probe's display-link callback must be committed when the sampling
///   observer runs, so samples see the frame's committed state;
/// - tail: a change made right after sampling must NOT be committed before the run loop sleeps
///   (checked by a beforeWaiting observer with the largest order), so no commit of that turn happens
///   after the sample;
/// - classic: a change made at order 1_000_000, checked just before (1_999_999) and after (2_000_001)
///   the nominal Core Animation commit observer order. Informational: it shows whether this OS still
///   commits in a beforeWaiting observer or only in the display-link frame update.
struct ObserverOrderReport: Codable, Sendable {
  var probeOrder = Int(ProbeRunLoopOrder.sample)
  var coreAnimationCommitOrder = Int(ProbeRunLoopOrder.coreAnimationCommit)
  var tailOrder = Int(ProbeRunLoopOrder.tail)
  var frameChecks = 0
  var frameCommittedAtSample = 0
  var tailChecks = 0
  var tailCommittedBeforeSleep = 0
  var classicChecks = 0
  var classicCommittedBeforeCommitOrder = 0
  var classicCommittedAtSample = 0

  var samplingAfterCommitVerified: Bool {
    frameChecks > 0 && frameCommittedAtSample == frameChecks && tailChecks > 0 && tailCommittedBeforeSleep == 0
  }

  private enum CodingKeys: String, CodingKey {
    case probeOrder, coreAnimationCommitOrder, tailOrder, frameChecks, frameCommittedAtSample, tailChecks
    case tailCommittedBeforeSleep, classicChecks, classicCommittedBeforeCommitOrder, classicCommittedAtSample
    case samplingAfterCommitVerified
  }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    probeOrder = try container.decode(Int.self, forKey: .probeOrder)
    coreAnimationCommitOrder = try container.decode(Int.self, forKey: .coreAnimationCommitOrder)
    tailOrder = try container.decode(Int.self, forKey: .tailOrder)
    frameChecks = try container.decode(Int.self, forKey: .frameChecks)
    frameCommittedAtSample = try container.decode(Int.self, forKey: .frameCommittedAtSample)
    tailChecks = try container.decode(Int.self, forKey: .tailChecks)
    tailCommittedBeforeSleep = try container.decode(Int.self, forKey: .tailCommittedBeforeSleep)
    classicChecks = try container.decode(Int.self, forKey: .classicChecks)
    classicCommittedBeforeCommitOrder = try container.decode(Int.self, forKey: .classicCommittedBeforeCommitOrder)
    classicCommittedAtSample = try container.decode(Int.self, forKey: .classicCommittedAtSample)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(probeOrder, forKey: .probeOrder)
    try container.encode(coreAnimationCommitOrder, forKey: .coreAnimationCommitOrder)
    try container.encode(tailOrder, forKey: .tailOrder)
    try container.encode(frameChecks, forKey: .frameChecks)
    try container.encode(frameCommittedAtSample, forKey: .frameCommittedAtSample)
    try container.encode(tailChecks, forKey: .tailChecks)
    try container.encode(tailCommittedBeforeSleep, forKey: .tailCommittedBeforeSleep)
    try container.encode(classicChecks, forKey: .classicChecks)
    try container.encode(classicCommittedBeforeCommitOrder, forKey: .classicCommittedBeforeCommitOrder)
    try container.encode(classicCommittedAtSample, forKey: .classicCommittedAtSample)
    try container.encode(samplingAfterCommitVerified, forKey: .samplingAfterCommitVerified)
  }
}

/// Runs the empirical order check next to the probe's sampling observer (see `ObserverOrderReport`).
@MainActor
final class RunLoopOrderCheck {
  /// Run-loop turns in which each check changes a layer (bounded, so the check does not force a
  /// commit on every turn for the whole run).
  static let budget = 1_200

  private(set) var report = ObserverOrderReport()
  private let frameLayer = CALayer()
  private let classicLayer = CALayer()
  private let tailLayer = CALayer()
  private var framePending = false
  private var classicPending = false
  private var tailPending = false
  private var observers: [CFRunLoopObserver] = []
  private var frameCount = 0

  func install(on window: UIWindow) {
    for layer in [frameLayer, classicLayer, tailLayer] {
      layer.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
      layer.opacity = 0
      layer.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull()]
      window.layer.addSublayer(layer)
    }
    addObserver(order: ProbeRunLoopOrder.witness) { $0.witnessFired() }
    addObserver(order: ProbeRunLoopOrder.preCommit) { $0.preCommitFired() }
    addObserver(order: ProbeRunLoopOrder.tail) { $0.tailFired() }
  }

  func remove() {
    for observer in observers { CFRunLoopObserverInvalidate(observer) }
    observers = []
    for layer in [frameLayer, classicLayer, tailLayer] { layer.removeFromSuperlayer() }
  }

  /// Display-link callback: change a layer that the sample must see committed.
  func frameFired() {
    frameCount += 1
    guard report.frameChecks < Self.budget else { return }
    frameLayer.position = CGPoint(x: CGFloat(frameCount % 997) + 0.5, y: 0.5)
    framePending = true
  }

  /// Sampling observer, before the sample is taken.
  func sampleWillBeTaken() {
    if framePending {
      framePending = false
      report.frameChecks += 1
      if Self.isCommitted(frameLayer) { report.frameCommittedAtSample += 1 }
    }
    if classicPending {
      classicPending = false
      report.classicChecks += 1
      if Self.isCommitted(classicLayer) { report.classicCommittedAtSample += 1 }
    }
  }

  /// Sampling observer, after the sample: change a layer nothing may commit before the run loop sleeps.
  func sampleWasTaken(beforeWaiting: Bool) {
    guard beforeWaiting, report.tailChecks < Self.budget, !tailPending, Self.isCommitted(tailLayer) else { return }
    tailLayer.position = Self.toggled(tailLayer.position)
    tailPending = true
  }

  private func witnessFired() {
    guard report.classicChecks < Self.budget, !classicPending, Self.isCommitted(classicLayer) else { return }
    classicLayer.position = Self.toggled(classicLayer.position)
    classicPending = true
  }

  private func preCommitFired() {
    guard classicPending else { return }
    if Self.isCommitted(classicLayer) { report.classicCommittedBeforeCommitOrder += 1 }
  }

  private func tailFired() {
    guard tailPending else { return }
    tailPending = false
    report.tailChecks += 1
    if Self.isCommitted(tailLayer) { report.tailCommittedBeforeSleep += 1 }
  }

  private func addObserver(order: CFIndex, _ handler: @escaping @MainActor (RunLoopOrderCheck) -> Void) {
    let observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, order
    ) { [weak self] _, _ in
      MainActor.assumeIsolated {
        if let self { handler(self) }
      }
    }
    guard let observer else { return }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    observers.append(observer)
  }

  private static func isCommitted(_ layer: CALayer) -> Bool {
    guard let presented = layer.presentation() else { return false }
    return presented.position == layer.position
  }

  private static func toggled(_ position: CGPoint) -> CGPoint {
    CGPoint(x: position.x == 0.5 ? 1.5 : 0.5, y: 0.5)
  }
}
