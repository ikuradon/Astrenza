import SwiftUI
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The scroll state the controller's momentum hold reads (`TimelineMomentumSource`), set by the simulation.
@MainActor
final class ScriptedMomentum: TimelineMomentumSource {
  var isDecelerating = false
  var isTracking = false

  /// The list decelerates with no finger on it (a momentum).
  var isCoasting: Bool { isDecelerating && !isTracking }
}

/// A broken rule in one simulated frame.
struct SimulationViolation: CustomStringConvertible, Hashable, Sendable {
  enum Kind: String, Sendable {
    /// The anchored row moved more than 1 pt from its expected position.
    case anchorMoved
    /// A static phase lost its anchored row.
    case anchorLost
    /// A cell on screen is not at its row's layout frame (stale attributes in UIKit).
    case cellOffLayout
    /// A measured row's laid-out height changed while the list decelerated.
    case heightChangedWhileDecelerating
    /// Rows were inserted or removed (top insert, gap load) while the list decelerated.
    case structureChangedWhileDecelerating
    /// Held growth was not applied in one batch at the end of the momentum.
    case releaseNotOneBatch
    /// The restored row did not land at its saved offset.
    case restoreMissed
    /// The simulation could not set up a scripted workload (no target row): the run proves nothing.
    case workloadMissing
    /// A late insert or removal (rule R11) applied while its position was on screen, in a frame without a user
    /// action (an indicator tap or pull-to-refresh).
    case lateChangeOnScreen
  }

  let frame: Int
  let phase: String
  let kind: Kind
  let detail: String

  var description: String { "frame \(frame) [\(phase)] \(kind.rawValue): \(detail)" }
}

/// The real collection container (`CollectionTimelineController` with its stack layout, height cache and
/// SwiftUI cells measured through the real path) in a window, stepped frame by frame with a test clock:
/// no display link, no timers, no sleeping. Every frame sets an explicit time, applies the user's scroll for
/// that frame, runs the store's tick and the controller's measure-ahead step, lays the window out, and then
/// checks the laid-out geometry: the anchored row (picked like the probe, `AnchorPicker.topAnchor`, rule R6) must be
/// within 1.0 pt of where the scripted motion puts it, and while the list decelerates no measured row may
/// change height and no row may be inserted or removed.
@MainActor
final class ContainerSimulation {
  static let frameDuration = 1.0 / 60
  static let threshold: CGFloat = 1.0
  /// iPhone 17 points; fixed, so the simulation does not depend on the simulator it runs on.
  static let windowSize = CGSize(width: 402, height: 874)
  /// The test clock's origin (any constant: only differences matter).
  static let startTime = 1_000.0

  let seed: UInt64
  let store: TimelineStore
  let controller: CollectionTimelineController
  let momentum = ScriptedMomentum()
  let window: UIWindow
  private(set) var time: Double
  private(set) var frame = 0
  /// Name of the phase checks are attributed to.
  private(set) var phase = "setup"
  /// Static phases keep their anchored row; moving phases hand it over to the next top anchor.
  private var isStaticPhase = true
  private(set) var violations: [SimulationViolation] = []
  /// Largest anchor deviation per phase, in points.
  private(set) var maxDeviation: [String: Double] = [:]
  /// Batches applied in the current frame.
  private(set) var frameBatches: [TimelineApplyBatch] = []
  /// The anchored row, its window top when pinned, and the content motion expected since then.
  private struct Pin {
    let id: TimelineRowID
    let minY: Double
    var expected: Double
  }

  private var pin: Pin?
  private var checking = false

  /// A fresh store for `seed` and a controller in a new window, laid out once.
  /// `restoring`: given to the store before the controller exists (relaunch restore). `eventCount`: a shorter
  /// timeline for cases that need many fresh lists (the gap row stays in the middle).
  init(
    seed: UInt64, mutant: CollectionTimelineMutant? = nil, restoring anchor: TimelineAnchor? = nil,
    eventCount: Int = SyntheticTimeline.defaultEventCount, prepare: (TimelineStore) -> Void = { _ in }
  ) {
    self.seed = seed
    time = Self.startTime
    store = TimelineStore(seed: seed, eventCount: eventCount, timeScale: 1, persistenceScope: "simulation")
    store.tick(now: time)
    prepare(store)
    if let anchor { store.requestRestore(anchor, holdsPosition: true) }
    controller = CollectionTimelineController(
      source: store, dynamicTypeSize: .large, activation: .none, mutant: mutant)
    controller.momentumSource = momentum
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
      preconditionFailure("the simulation needs the test host's window scene")
    }
    window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: Self.windowSize)
    window.rootViewController = controller
    window.isHidden = false
    // Frames are driven by `step`, never by the display link.
    controller.stopMeasuringAhead()
    window.layoutIfNeeded()
    store.addApplyObserver { [weak self] batch in self?.frameBatches.append(batch) }
    activateVisibleRows()
  }

  /// Removes the window (call at the end of a test).
  func tearDown() {
    window.isHidden = true
    window.rootViewController = nil
  }

  var collectionView: UICollectionView {
    guard let collectionView = controller.collectionView else { preconditionFailure("controller has no list") }
    return collectionView
  }

  // MARK: Phases

  /// Starts a measured phase named `name` and pins its anchored row. `moving`: the content is scrolled in it.
  func begin(_ name: String, moving: Bool) {
    phase = name
    isStaticPhase = !moving
    pin = nil
    checking = true
    repin()
  }

  /// Unmeasured work (setup jumps, settling): no anchor checks.
  func beginSetup(_ name: String) {
    phase = "setup \(name)"
    checking = false
    pin = nil
  }

  func record(_ kind: SimulationViolation.Kind, _ detail: String) {
    violations.append(SimulationViolation(frame: frame, phase: phase, kind: kind, detail: detail))
  }

  // MARK: Frames

  /// One display frame. `scroll`: the user's (finger or deceleration) content motion this frame, in points
  /// (positive = content moves up). `userAction`: the user asked to see what waits (indicator tap,
  /// pull-to-refresh), so a late change may apply on screen in this frame. `before`: work done at the start of the
  /// frame (queued mutations).
  func step(scroll: CGFloat = 0, userAction: Bool = false, before: () -> Void = {}) {
    frame += 1
    time += Self.frameDuration
    let coasting = momentum.isCoasting
    let heights = coasting ? measuredHeights() : [:]
    frameBatches.removeAll()
    before()
    if scroll != 0 {
      // As UIKit's pan or deceleration does: the delegate sees the scroll (and measures rows coming near).
      collectionView.contentOffset.y += scroll
    }
    let geometry = LayoutSnapshot(controller: controller)
    store.tick(now: time)
    controller.measureAhead()
    window.layoutIfNeeded()
    activateVisibleRows()
    let scripted = frameBatches.reduce(0) { $0 + Double($1.scrollDelta) }
    checkAnchor(expectedMotion: -Double(scroll) - scripted)
    if checking { checkCellsAtLayoutFrames() }
    if coasting {
      checkHeldHeights(heights)
      checkNoStructureChange()
    }
    if !userAction { checkLateChangesOffScreen(geometry) }
  }

  /// `count` frames without user motion.
  func idle(_ count: Int, each: (Int) -> Void = { _ in }) {
    for index in 0..<count { step { each(index) } }
  }

  /// Rows on screen get their resolves scheduled, as the row view's `onAppear` does in the app (the
  /// simulation's controller has no activation handler, so this is the only path, in a fixed order).
  private func activateVisibleRows() {
    for indexPath in collectionView.indexPathsForVisibleItems.sorted() where indexPath.item < controller.ids.count {
      store.activate(controller.ids[indexPath.item])
    }
  }

  // MARK: Geometry

  /// The visible region in window coordinates; its top is the ruler.
  var viewport: CGRect {
    collectionView.convert(collectionView.bounds.inset(by: collectionView.adjustedContentInset), to: window)
  }

  /// Laid-out cells in window coordinates.
  func rowFrames() -> [RowFrame] {
    let collectionView = collectionView
    return collectionView.indexPathsForVisibleItems.sorted().compactMap { indexPath in
      guard indexPath.item < controller.ids.count, let cell = collectionView.cellForItem(at: indexPath) else {
        return nil
      }
      let frame = collectionView.convert(cell.frame, to: window)
      return RowFrame(rowID: controller.ids[indexPath.item], minY: Double(frame.minY), height: Double(frame.height))
    }
  }

  /// Rows that overlap the viewport by more than the visibility tolerance.
  func visibleRows() -> [RowFrame] {
    let viewport = viewport
    let tolerance = ProbeViewport.visibilityTolerance
    return rowFrames().filter {
      min($0.minY + $0.height, Double(viewport.maxY)) - max($0.minY, Double(viewport.minY)) > tolerance
    }
  }

  /// The probe's top anchor in the laid-out geometry and its offset from the ruler.
  func topAnchor() -> (frame: RowFrame, offset: Double)? {
    AnchorPicker.topAnchor(rows: visibleRows(), rulerY: Double(viewport.minY), bottomY: Double(viewport.maxY))
  }

  /// Laid-out heights of every measured row.
  func measuredHeights() -> [TimelineRowID: CGFloat] {
    guard let cache = controller.heightCache, controller.layout.count == controller.ids.count else { return [:] }
    var heights: [TimelineRowID: CGFloat] = [:]
    for (index, id) in controller.ids.enumerated() where cache.isMeasured(id) {
      heights[id] = controller.layout.heights[index]
    }
    return heights
  }

  // MARK: Checks

  private func repin() {
    guard let top = topAnchor() else {
      pin = nil
      return
    }
    pin = Pin(id: top.frame.rowID, minY: top.frame.minY, expected: 0)
  }

  /// Every cell on screen is drawn at its row's layout frame (UIKit holds no stale attributes).
  private func checkCellsAtLayoutFrames() {
    let collectionView = collectionView
    let layout = controller.layout
    let stale = collectionView.indexPathsForVisibleItems.sorted().compactMap { indexPath -> String? in
      guard indexPath.item < layout.count, let cell = collectionView.cellForItem(at: indexPath) else { return nil }
      let expected = layout.frame(of: indexPath.item)
      guard
        abs(expected.minY - cell.frame.minY) > Self.geometryNoise
          || abs(expected.height - cell.frame.height) > Self.geometryNoise
      else { return nil }
      return "\(controller.ids[indexPath.item].rawValue) drawn at \(Self.format(Double(cell.frame.minY)))"
        + "+\(Self.format(Double(cell.frame.height))), layout \(Self.format(Double(expected.minY)))"
        + "+\(Self.format(Double(expected.height)))"
    }
    guard !stale.isEmpty else { return }
    record(.cellOffLayout, stale.joined(separator: "; "))
  }

  /// Floating point noise of content coordinates far down the list.
  static let geometryNoise: CGFloat = 1e-6

  private func checkAnchor(expectedMotion: Double) {
    guard checking else { return }
    guard var current = pin else {
      repin()
      return
    }
    current.expected += expectedMotion
    guard let row = visibleRows().first(where: { $0.rowID == current.id }) else {
      if isStaticPhase {
        record(.anchorLost, "\(current.id.rawValue) is not on screen")
      } else {
        checkPinLeftByScroll(current)
      }
      repin()
      return
    }
    let deviation = row.minY - current.minY - current.expected
    maxDeviation[phase] = max(maxDeviation[phase] ?? 0, abs(deviation))
    if abs(deviation) > Double(Self.threshold) {
      record(.anchorMoved, "\(current.id.rawValue) off by \(Self.format(deviation)) pt; \(state())")
    }
    pin = current
    // Moving phases follow the probe's top anchor: once the row's top passed the ruler, the next row is it.
    if !isStaticPhase, let top = topAnchor(), top.frame.rowID != current.id { repin() }
  }

  /// A moving phase hands the pin over when its row leaves the screen, but only when the commanded motion
  /// takes it there: a pinned row whose expected position still overlaps the viewport (by more than the
  /// visibility tolerance) and that is gone was moved off screen by something else (a jump). A row the list
  /// no longer has (removed) is handed over without a check.
  private func checkPinLeftByScroll(_ pin: Pin) {
    guard let index = controller.indexByID[pin.id], index < controller.layout.count else { return }
    let expectedMinY = pin.minY + pin.expected
    let height = Double(controller.layout.heights[index])
    let viewport = viewport
    let overlap = min(expectedMinY + height, Double(viewport.maxY)) - max(expectedMinY, Double(viewport.minY))
    guard overlap > ProbeViewport.visibilityTolerance else { return }
    let laidOut = collectionView.convert(CGPoint(x: 0, y: controller.layout.top(of: index)), to: window).y
    let deviation = Double(laidOut) - expectedMinY
    maxDeviation[phase] = max(maxDeviation[phase] ?? 0, abs(deviation))
    record(
      .anchorMoved,
      "\(pin.id.rawValue) left the viewport, expected at \(Self.format(expectedMinY - Double(viewport.minY))) pt "
        + "from the ruler, laid out off by \(Self.format(deviation)) pt; \(state())")
  }

  /// Rule R11, judged from the geometry before this frame's batches (after the user's motion): every late insert
  /// (a row of the synthetic source's `l` stream) landed at a boundary outside the collection view's bounds, and
  /// every late removal (a removed row other than a gap row) was outside them.
  private func checkLateChangesOffScreen(_ geometry: LayoutSnapshot) {
    var onScreen: [String] = []
    for batch in frameBatches {
      let late = Set(batch.insertedIDs.filter { $0.rawValue.hasPrefix("l") })
      for (index, id) in batch.rowIDs.enumerated() where late.contains(id) && index > 0 {
        let above = batch.rowIDs[index - 1]
        guard !late.contains(above), let frame = geometry.frame(of: above) else { continue }
        if frame.maxY > geometry.bounds.minY && frame.maxY < geometry.bounds.maxY {
          onScreen.append("insert below \(above.rawValue) at \(Self.format(Double(frame.maxY - geometry.bounds.minY)))")
        }
      }
      for id in batch.removedIDs where !id.rawValue.hasPrefix("gap") {
        guard let frame = geometry.frame(of: id) else { continue }
        if frame.maxY > geometry.bounds.minY && frame.minY < geometry.bounds.maxY {
          onScreen.append("removal of \(id.rawValue) at \(Self.format(Double(frame.minY - geometry.bounds.minY)))")
        }
      }
    }
    guard !onScreen.isEmpty else { return }
    record(.lateChangeOnScreen, onScreen.joined(separator: ", ") + " pt from the bounds' top; \(state())")
  }

  /// No batch of a decelerating frame inserted or removed rows.
  private func checkNoStructureChange() {
    let changed = frameBatches.filter { !$0.insertedIDs.isEmpty || !$0.removedIDs.isEmpty }
    guard !changed.isEmpty else { return }
    let detail = changed.map { "+\($0.insertedIDs.count) -\($0.removedIDs.map(\.rawValue))" }
    record(.structureChangedWhileDecelerating, detail.joined(separator: ", ") + "; \(state())")
  }

  private func checkHeldHeights(_ before: [TimelineRowID: CGFloat]) {
    let after = measuredHeights()
    let changed = before.compactMap { id, height -> String? in
      guard let now = after[id], now != height else { return nil }
      return "\(id.rawValue) \(Self.format(Double(height)))->\(Self.format(Double(now)))"
    }
    guard !changed.isEmpty else { return }
    record(.heightChangedWhileDecelerating, changed.sorted().joined(separator: ", "))
  }

  /// The container's state for a violation message: offset, the controller's reference, this frame's batches.
  func state() -> String {
    let reference = controller.currentReference().map { "\($0.id.rawValue)@\(Self.format(Double($0.offset)))" }
    let top = topAnchor().map { "\($0.frame.rowID.rawValue)@\(Self.format($0.offset))" }
    let batches = frameBatches.map { batch in
      let growth = batch.heightChanges.map { "\($0.key.rawValue):\($0.value.map { Self.format($0) } ?? "?")" }
      return
        "{+\(batch.insertedIDs.count) -\(batch.removedIDs.count) growth [\(growth.sorted().joined(separator: " "))]"
        + " scroll \(Self.format(Double(batch.scrollDelta)))}"
    }
    return "offset \(Self.format(Double(collectionView.contentOffset.y))) reference \(reference ?? "none") "
      + "top \(top ?? "none") momentum \(momentum.isDecelerating)/\(momentum.isTracking) "
      + "batches \(batches.joined(separator: " "))"
  }

  nonisolated static func format(_ value: Double) -> String { String(format: "%.3f", value) }
}

/// The container's layout and bounds at one moment (content coordinates), for judging positions afterwards.
@MainActor
struct LayoutSnapshot {
  let bounds: CGRect
  private let indexByID: [TimelineRowID: Int]
  private let tops: [CGFloat]
  private let heights: [CGFloat]

  init(controller: CollectionTimelineController) {
    bounds = controller.collectionView?.bounds ?? .zero
    indexByID = controller.indexByID
    heights = controller.layout.heights
    tops = controller.layout.tops
  }

  func frame(of id: TimelineRowID) -> CGRect? {
    guard let index = indexByID[id], index < heights.count else { return nil }
    return CGRect(x: 0, y: tops[index], width: bounds.width, height: heights[index])
  }
}
