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

  func stopDecelerating() { isDecelerating = false }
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
  /// The source the container shows: the synthetic store, or the home timeline on real data.
  let source: any TimelineSource
  /// Advances the source by one frame (its tick).
  private let tickSource: @MainActor (Double) -> Void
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
  /// Frames in which a batch removed the anchored row and another row took over (decision 0002, "Removed anchor").
  var anchorRemovals = 0
  /// Frames in which a gap load kept the row above its anchored gap row in place.
  var gapAnchorHolds = 0
  /// Batches applied in the current frame.
  private(set) var frameBatches: [TimelineApplyBatch] = []
  /// The anchored row, its window top when pinned, and the content motion expected since then.
  private struct Pin {
    let id: TimelineRowID
    let minY: Double
    var expected: Double
  }

  private var pin: Pin?
  /// The row the phase keeps in place now (the R6 pick when the phase began, or the row that took its place).
  var pinnedRow: TimelineRowID? { pin?.id }
  private var checking = false
  /// The row whose position the anchor check measured in the last frame, if it measured one.
  private(set) var judgedRow: TimelineRowID?
  /// Checked frames in which the anchor check measured no row (no row was pinned, or none was on screen to take over).
  private(set) var unjudgedFrames = 0
  /// Frames of moving phases whose scroll took the pinned row out of view, so the check followed R6's pick instead.
  private(set) var scrollHandoffs = 0
  /// Rows a late insert (R11) brought, and removals that are late removals: the synthetic source's `l` rows and every
  /// removal but a gap row's by default; the home source says which of its inserts were late.
  var isLateInsert: (TimelineRowID) -> Bool = { $0.rawValue.hasPrefix("l") }
  var isLateRemoval: (TimelineRowID) -> Bool = { !$0.rawValue.hasPrefix("gap") }
  /// Also judge as a late insert every row a batch inserted between rows it kept, whatever the source calls it.
  var judgesLateInsertsByPosition = false
  /// A row a batch inserted or removed because the user asked for it, so it may apply on screen: what a tapped gap
  /// row's load brought, and the row itself when the load closed its gap.
  var isAskedChange: (TimelineApplyBatch, TimelineRowID) -> Bool = { _, _ in false }
  /// An older page appended below the last row may apply during a momentum (decision 0002 "Hold": not held).
  var allowsAppendsWhileDecelerating = false
  /// Checks `undeclaredHeightChange` in every frame.
  var checksUndeclaredHeightChanges = false

  init(
    timeline: SyntheticTimeline, mutant: CollectionTimelineMutant? = nil, restoring anchor: TimelineAnchor? = nil,
    reuseMeasurement: RowHeightCache.MeasurementReuse? = nil, prepare: (TimelineStore) -> Void
  ) {
    seed = timeline.seed
    time = Self.startTime
    let store = TimelineStore(timeline: timeline, persistenceScope: "simulation")
    source = store
    tickSource = { store.tick(now: $0) }
    store.tick(now: time)
    prepare(store)
    if let anchor { store.requestRestore(anchor, holdsPosition: true) }
    controller = CollectionTimelineController(
      source: store, dynamicTypeSize: .large, activation: .none, mutant: mutant)
    controller.reuseMeasurement = reuseMeasurement
    controller.momentumSource = momentum
    window = Self.makeWindow(controller)
    finishSetUp()
  }

  /// The home timeline's source (`HomeTimelineSource`), already given its first page; ticked once here. `listFirst`:
  /// the list is built and laid out before that first tick, so the first page (and a relaunch's restore) reaches it as
  /// a batch, as when the app's list appears before the source's first display frame; otherwise the tick comes first.
  init(
    home: HomeTimelineSource, seed: UInt64 = 0, mutant: CollectionTimelineMutant? = nil, listFirst: Bool = false
  ) {
    self.seed = seed
    time = Self.startTime
    source = home
    tickSource = { home.tick(now: $0) }
    if !listFirst { home.tick(now: time) }
    controller = CollectionTimelineController(
      source: home, dynamicTypeSize: .large, activation: .none, mutant: mutant)
    controller.momentumSource = momentum
    window = Self.makeWindow(controller)
    if listFirst {
      controller.stopMeasuringAhead()
      window.layoutIfNeeded()
      home.tick(now: time)
    }
    finishSetUp()
  }

  /// The synthetic source (every case but the home timeline's).
  var store: TimelineStore {
    guard let store = source as? TimelineStore else { preconditionFailure("not the synthetic source") }
    return store
  }

  private static func makeWindow(_ controller: CollectionTimelineController) -> UIWindow {
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
      preconditionFailure("the simulation needs the test host's window scene")
    }
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: Self.windowSize)
    window.rootViewController = controller
    window.isHidden = false
    return window
  }

  private func finishSetUp() {
    // Frames are driven by `step`, never by the display link.
    controller.stopMeasuringAhead()
    window.layoutIfNeeded()
    source.addApplyObserver { [weak self] batch in self?.frameBatches.append(batch) }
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

  /// Starts a static phase pinning row `id` where it is now (a relaunch restore: the restored row, which the
  /// container holds until the first touch or scroll, not the R6 pick).
  func begin(_ name: String, pinning id: TimelineRowID) {
    phase = name
    isStaticPhase = true
    checking = true
    pin = visibleRows().first { $0.rowID == id }.map { Pin(id: id, minY: $0.minY, expected: 0) }
    if pin == nil { record(.restoreMissed, "\(id.rawValue) not on screen to pin") }
  }

  /// The row's laid-out top minus the ruler (`nil`: no such row).
  func offset(of id: TimelineRowID) -> CGFloat? {
    guard let index = controller.indexByID[id], index < controller.layout.count else { return nil }
    return controller.layout.top(of: index) - controller.rulerY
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
  /// (positive = content moves up). `userAction`: the user asked to see what waits (the pill's tap,
  /// pull-to-refresh), so a late change may apply on screen in this frame. `before`: work done at the start of the
  /// frame (queued mutations).
  func step(scroll: CGFloat = 0, userAction: Bool = false, before: () -> Void = {}) {
    frame += 1
    time += Self.frameDuration
    let coasting = momentum.isCoasting
    let heights = coasting || checksUndeclaredHeightChanges ? measuredHeights() : [:]
    frameBatches.removeAll()
    let rowsBefore = (ids: controller.ids, heights: controller.layout.heights)
    before()
    if scroll != 0 {
      // As UIKit's pan or deceleration does: the delegate sees the scroll (and measures rows coming near).
      collectionView.contentOffset.y += scroll
    }
    let geometry = LayoutSnapshot(controller: controller)
    tickSource(time)
    controller.measureAhead()
    window.layoutIfNeeded()
    activateVisibleRows()
    let scripted = frameBatches.reduce(0) { $0 + Double($1.scrollDelta) }
    checkAnchor(
      expectedMotion: -Double(scroll) - scripted, userMotion: -Double(scroll), rowsBefore: rowsBefore,
      geometry: geometry)
    if checking { checkCellsAtLayoutFrames() }
    if coasting {
      checkHeldHeights(heights)
      checkNoStructureChange()
    }
    if checksUndeclaredHeightChanges { checkDeclaredHeights(heights) }
    if !userAction { checkLateChangesOffScreen(geometry) }
  }

  /// `count` frames without user motion.
  func idle(_ count: Int, each: (Int) -> Void = { _ in }) {
    for index in 0..<count { step { each(index) } }
  }

  /// Rows on screen get their resolves scheduled, as the row view's `onAppear` does in the app (the
  /// simulation's controller has no activation handler, so this is the only path, in a fixed order).
  private func activateVisibleRows() {
    guard let store = source as? TimelineStore else { return }
    for indexPath in collectionView.indexPathsForVisibleItems.sorted() where indexPath.item < controller.ids.count {
      store.activate(controller.ids[indexPath.item])
    }
  }

  // MARK: Checks

  private func repin() {
    guard let top = topAnchor() else {
      pin = nil
      return
    }
    pin = Pin(id: top.frame.rowID, minY: top.frame.minY, expected: 0)
  }

  /// Floating point noise of content coordinates far down the list.
  static let geometryNoise: CGFloat = 1e-6

  private func checkAnchor(
    expectedMotion: Double, userMotion: Double, rowsBefore: RowsBefore, geometry: LayoutSnapshot
  ) {
    judgedRow = nil
    guard checking else { return }
    guard var current = pin else {
      noteUnjudged("no row was pinned")
      repin()
      return
    }
    if !isStaticPhase, !geometry.shows(current.id, insets: controller.barInsets) {
      // The scroll took the pinned row out of view before the batches met the layout: the container keeps R6's pick
      // of that layout, so the check follows it there (its top before the frame's motion), and the batch rules below
      // apply to it.
      guard let top = rowAnchoredAfterScroll(geometry) else {
        noteUnjudged("no row on screen after the scroll")
        repin()
        return
      }
      scrollHandoffs += 1
      current = Pin(id: top.id, minY: top.minY - userMotion, expected: 0)
    }
    // A row the container keeps by a batch's rule in this frame, which may be off screen (above an anchored gap row).
    var kept = false
    if let handedOver = rowTakingOver(
      current.id, top: current.minY + current.expected, motion: userMotion, rowsBefore: rowsBefore)
    {
      current = Pin(id: handedOver.id, minY: handedOver.minY, expected: 0)
      kept = handedOver.isKept
    } else if !isStaticPhase, let next = rowKeptAtGrowth(of: current.id, geometry: geometry) {
      // The frame's expected motion adds the user's scroll again, which the layout the batch met already holds.
      let top = next.minY - userMotion
      // The batch can also fill that row's gap or remove it: the container applies those rules to the row it kept.
      let taken = rowTakingOver(next.id, top: top, motion: userMotion, rowsBefore: rowsBefore)
      current = Pin(id: taken?.id ?? next.id, minY: taken?.minY ?? top, expected: 0)
      kept = taken?.isKept ?? true
    }
    current.expected += expectedMotion
    guard let row = visibleRows().first(where: { $0.rowID == current.id }) else {
      let inList = controller.indexByID[current.id].map { $0 < controller.layout.count } ?? false
      if (isStaticPhase && !kept) || !inList {
        // A row gone from the list has no place to be judged; a scroll does not take a row from the list.
        record(.anchorLost, "\(current.id.rawValue) is not \(inList ? "on screen" : "in the list")")
        judgedRow = current.id
      } else {
        // On screen before the batches (else the scroll handed it over above), so a batch took it out of view, or a
        // batch's rule kept it there: the reader's post moves with it.
        checkOffScreen(current, reason: kept ? "kept off screen" : "taken out of view by a batch")
        judgedRow = current.id
      }
      repin()
      return
    }
    judgedRow = current.id
    let deviation = row.minY - current.minY - current.expected
    maxDeviation[phase] = max(maxDeviation[phase] ?? 0, abs(deviation))
    if abs(deviation) > Double(Self.threshold) {
      record(.anchorMoved, "\(current.id.rawValue) off by \(Self.format(deviation)) pt; \(state())")
    }
    pin = current
    // Moving phases follow the probe's top anchor: once the row's top passed the ruler, the next row is it.
    if !isStaticPhase, let top = topAnchor(), top.frame.rowID != current.id { repin() }
  }

  /// Measures a pinned row that is out of view, and in the list, at its layout position against where it is expected,
  /// with the same threshold as a row on screen: the probe cannot see it there, but the reader's post moves with it.
  /// `reason` says why it is judged off screen.
  private func checkOffScreen(_ pin: Pin, reason: String) {
    guard let index = controller.indexByID[pin.id], index < controller.layout.count else { return }
    let expectedMinY = pin.minY + pin.expected
    let height = Double(controller.layout.heights[index])
    let viewport = viewport
    let overlap = min(expectedMinY + height, Double(viewport.maxY)) - max(expectedMinY, Double(viewport.minY))
    let laidOut = collectionView.convert(CGPoint(x: 0, y: controller.layout.top(of: index)), to: window).y
    let deviation = Double(laidOut) - expectedMinY
    maxDeviation[phase] = max(maxDeviation[phase] ?? 0, abs(deviation))
    guard abs(deviation) > Double(Self.threshold) else { return }
    let gone = overlap > ProbeViewport.visibilityTolerance ? "left the viewport" : reason
    record(
      .anchorMoved,
      "\(pin.id.rawValue) \(gone), expected at \(Self.format(expectedMinY - Double(viewport.minY))) pt "
        + "from the ruler, laid out off by \(Self.format(deviation)) pt; \(state())")
  }

  /// No batch of a decelerating frame inserted or removed rows.
  private func checkNoStructureChange() {
    let changed = frameBatches.filter {
      (!$0.insertedIDs.isEmpty || !$0.removedIDs.isEmpty) && !(allowsAppendsWhileDecelerating && Self.onlyAppends($0))
    }
    guard !changed.isEmpty else { return }
    let detail = changed.map { "+\($0.insertedIDs.count) -\($0.removedIDs.map(\.rawValue))" }
    record(.structureChangedWhileDecelerating, detail.joined(separator: ", ") + "; \(state())")
  }
}

extension ContainerSimulation {
  /// A fresh store for `seed` and a controller in a new window, laid out once.
  /// `restoring`: given to the store before the controller exists (relaunch restore). `eventCount`: a shorter
  /// timeline for cases that need many fresh lists (the gap row stays in the middle).
  convenience init(
    seed: UInt64, mutant: CollectionTimelineMutant? = nil, restoring anchor: TimelineAnchor? = nil,
    eventCount: Int = SyntheticTimeline.defaultEventCount, prepare: (TimelineStore) -> Void = { _ in }
  ) {
    self.init(
      timeline: SyntheticTimeline(seed: seed, count: eventCount), mutant: mutant, restoring: anchor, prepare: prepare)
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

  /// A checked frame in which the anchor check measured no row: counted, and recorded as a violation when a batch
  /// applied in it, since a batch's change in a frame the check does not judge would pass unseen.
  private func noteUnjudged(_ detail: String) {
    unjudgedFrames += 1
    guard !frameBatches.isEmpty else { return }
    record(.unjudgedBatchFrame, "\(detail); \(state())")
  }
}
