import SwiftUI
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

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
/// checks the laid-out geometry: the row the container keeps (`AnchorChain`: R6's pick, `AnchorPicker.topAnchor`, and
/// the rows the container's rules keep in its place) must be within 1.0 pt of where the frame's commanded motion puts
/// it, and while the list decelerates no measured row may change height and no row may be inserted or removed.
@MainActor
final class ContainerSimulation {
  static let frameDuration = 1.0 / 60
  static let threshold: CGFloat = 1.0
  /// iPhone 17 points; fixed, so the simulation does not depend on the simulator it runs on.
  static let windowSize = CGSize(width: 402, height: 874)
  /// iPhone 17 Pro Max points, for a list that has to be shorter than the screen.
  static let largeWindowSize = CGSize(width: 440, height: 956)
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
  private(set) var violations: [SimulationViolation] = []
  /// Largest anchor deviation per phase, in points.
  private(set) var maxDeviation: [String: Double] = [:]
  /// Batches applied in the current frame.
  private(set) var frameBatches: [TimelineApplyBatch] = []
  /// The restore the container must hold, from the requests and the user's actions.
  private let hold: RestoreHold
  /// The rows the container keeps, change by change, and where they must be.
  private lazy var chain = AnchorChain(self, hold: hold)
  /// Calls the chain before the container applies a batch (registered on the source before the container's view
  /// loads, so it runs before the container's own observer).
  private let beforeApply = BatchRelay()
  /// The list's delegate: passes every call to the container, and tells the check first when the list scrolls.
  private let delegateRelay = ScrollRelay()
  /// The row the check keeps in place now (R6's pick when the phase began, or the row the last change kept).
  var pinnedRow: TimelineRowID? { chain.kept?.id }
  private var checking = false
  /// The row the anchor check judged at the end of the last frame.
  private(set) var judgedRow: TimelineRowID?
  /// The rows the container kept in the last frame, in order, from the frame's reference to the row judged.
  var rowsKeptInFrame: [TimelineRowID] { chain.keptInFrame }
  /// Batches that removed the row they would have kept, so that a surviving row took its place (decision 0002,
  /// "Removed anchor").
  var anchorRemovals: Int { chain.anchorRemovals }
  /// Batches whose gap load kept the row above the gap row they would have kept.
  var gapAnchorHolds: Int { chain.gapAnchorHolds }
  var olderEndHolds: Int { chain.olderEndHolds }
  /// Batches that kept the tapped row's lower neighbour by the upper-half exception.
  var exceptionHolds: Int { chain.exceptionHolds }
  /// Frames that ended on another kept row than the one they began with.
  var handoffs: Int { chain.handoffs }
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
  /// Scrolls the list's delegate saw that the container did not make: the user's (a step's `scroll`), and any UIKit
  /// made itself, such as clamping the offset into a shorter content.
  private(set) var scrollsNotByTheContainer = 0

  init(
    timeline: SyntheticTimeline, mutant: CollectionTimelineMutant? = nil, restoring anchor: TimelineAnchor? = nil,
    reuseMeasurement: RowHeightCache.MeasurementReuse? = nil, prepare: (TimelineStore) -> Void
  ) {
    seed = timeline.seed
    time = Self.startTime
    let store = TimelineStore(timeline: timeline, persistenceScope: "simulation")
    source = store
    let hold = RestoreHold(source: store)
    self.hold = hold
    tickSource = { store.tick(now: $0) }
    store.tick(now: time)
    prepare(store)
    if let anchor { store.requestRestore(anchor, holdsPosition: true) }
    controller = CollectionTimelineController(
      source: store, dynamicTypeSize: .large, activation: .none, mutant: mutant)
    hold.controller = controller
    controller.reuseMeasurement = reuseMeasurement
    controller.momentumSource = momentum
    store.addApplyObserver { [beforeApply] in beforeApply.handler?($0) }
    window = Self.makeWindow(controller)
    finishSetUp()
  }

  /// The home timeline's source (`HomeTimelineSource`), already given its first page; ticked once here. `listFirst`:
  /// the list is built and laid out before that first tick, so the first page (and a relaunch's restore) reaches it as
  /// a batch, as when the app's list appears before the source's first display frame; otherwise the tick comes first.
  init(
    home: HomeTimelineSource, seed: UInt64 = 0, mutant: CollectionTimelineMutant? = nil, listFirst: Bool = false,
    windowSize: CGSize = ContainerSimulation.windowSize
  ) {
    self.seed = seed
    time = Self.startTime
    source = home
    let hold = RestoreHold(source: home)
    self.hold = hold
    tickSource = { home.tick(now: $0) }
    if !listFirst { home.tick(now: time) }
    controller = CollectionTimelineController(
      source: home, dynamicTypeSize: .large, activation: .none, mutant: mutant)
    hold.controller = controller
    controller.momentumSource = momentum
    home.addApplyObserver { [beforeApply] in beforeApply.handler?($0) }
    window = Self.makeWindow(controller, size: windowSize)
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

  private static func makeWindow(
    _ controller: CollectionTimelineController, size: CGSize = ContainerSimulation.windowSize
  ) -> UIWindow {
    guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
      preconditionFailure("the simulation needs the test host's window scene")
    }
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: size)
    window.rootViewController = controller
    window.isHidden = false
    return window
  }

  private func finishSetUp() {
    controller.followMotion = .jump
    // The tests script the way back from a pull (`closeRefreshBand`, `bounceToTop`), as UIKit animates it.
    controller.pull?.goes = { _, _ in }
    controller.pull?.feel = { _ in }
    // Any scroll the delegate sees ends the restore's hold, as `scrollViewDidScroll` does, unless the container is
    // adjusting the offset itself; the check is told before the container measures for that scroll.
    delegateRelay.target = controller
    delegateRelay.willScroll = { [weak self] in
      guard let self, !controller.isAdjusting else { return }
      scrollsNotByTheContainer += 1
      hold.end()
    }
    collectionView.delegate = delegateRelay
    // Frames are driven by `step`, never by the display link.
    controller.stopMeasuringAhead()
    window.layoutIfNeeded()
    beforeApply.handler = { [weak self] batch in
      guard let self else { return }
      if checking {
        chain.batchWillApply(batch)
      } else {
        hold.end(removing: batch.removedIDs)
        if !batch.scrollRequests.isEmpty { hold.end() }
      }
    }
    hold.changed = { [weak self] landed in
      guard let self, checking else { return }
      chain.restoreChanged(landed: landed)
    }
    source.addApplyObserver { [weak self] batch in
      guard let self else { return }
      frameBatches.append(batch)
      if checking { chain.batchDidApply() }
    }
    guard let cache = controller.heightCache else { preconditionFailure("the container measured no row") }
    // The first measurement in a layout starts a change that keeps the container's reference in place: the chain takes
    // the layout that change meets, before its heights change.
    let measure = cache.reuseMeasurement
    cache.reuseMeasurement = { [weak self] row, key, scale, fit in
      if let self, checking { chain.willMeasure(key: key) }
      return measure?(row, key, scale, fit) ?? fit()
    }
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

  /// Starts a measured phase named `name` and keeps R6's pick where it is now. `moving` says whether the content is
  /// scrolled in it, for the reader: both kinds of phase are judged by the same rule, frame by frame.
  func begin(_ name: String, moving _: Bool) {
    phase = name
    checking = true
    chain.begin()
  }

  /// Starts a static phase keeping row `id` where it is now (a relaunch restore: the restored row, which the
  /// container holds until the first touch or scroll, not the R6 pick).
  func begin(_ name: String, pinning id: TimelineRowID) {
    phase = name
    checking = true
    chain.begin()
    hold.resolve()
    if hold.row != id {
      record(.restoreMissed, "\(id.rawValue) is not the row a landed restore holds")
    }
    if !visibleRows().contains(where: { $0.rowID == id }) {
      record(.restoreMissed, "\(id.rawValue) not on screen to pin")
    }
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
  }

  func record(_ kind: SimulationViolation.Kind, _ detail: String) {
    violations.append(SimulationViolation(frame: frame, phase: phase, kind: kind, detail: detail))
  }

  // MARK: Frames

  /// One display frame. `scroll`: the user's (finger or deceleration) content motion this frame, in points
  /// (positive = content moves up). `userAction`: the user asked to see what waits (the pill's tap,
  /// pull-to-refresh), so a late change may apply on screen in this frame. `before`: work done at the start of the
  /// frame (queued mutations). `afterScroll`: a test's work once the delegate saw the scroll, before any batch (a fault
  /// in the container's handling of the scroll, or a look at the layout the batches meet); it comes last, because a
  /// trailing closure goes to the first closure parameter.
  func step(
    scroll: CGFloat = 0, userAction: Bool = false, before: () -> Void = {}, afterScroll: () -> Void = {}
  ) {
    frame += 1
    time += Self.frameDuration
    let coasting = momentum.isCoasting
    let heights = coasting || checksUndeclaredHeightChanges ? measuredHeights() : [:]
    frameBatches.removeAll()
    hold.resolve()
    let pastEndByScroll = collectionView.contentOffset.y + scroll - contentEnd
    if checking { chain.beginFrame() }
    before()
    if scroll != 0 {
      if checking { chain.scroll(by: scroll) }
      // As UIKit's pan or deceleration does: the delegate sees the scroll (and measures rows coming near).
      collectionView.contentOffset.y += scroll
    }
    afterScroll()
    let geometry = LayoutSnapshot(controller: controller)
    // The container's momentum poll, at the start of the tick, sees the touch.
    if momentum.isTracking { hold.end() }
    tickSource(time)
    controller.measureAhead()
    window.layoutIfNeeded()
    activateVisibleRows()
    judgedRow = checking ? chain.judge() : nil
    if checking {
      checkCellsAtLayoutFrames()
      checkOffsetWithinContent(pastEndByScroll: pastEndByScroll)
    }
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

  /// Floating point noise of content coordinates far down the list.
  static let geometryNoise: CGFloat = 1e-6

  /// The largest offset inside the content the layout reports.
  private var contentEnd: CGFloat { controller.maximumOffsetY(contentHeight: controller.layout.contentHeight) }

  /// The frame's changes left the offset no further past the content's end than the user's motion took it, to half a
  /// point (an offset a test placed past the end, like a bounce, gets no end space for that part).
  private func checkOffsetWithinContent(pastEndByScroll: CGFloat) {
    let past = collectionView.contentOffset.y - contentEnd
    if past > max(0, pastEndByScroll) + 0.5 {
      record(.offsetPastEnd, "\(Self.format(past)) pt past the content's end")
    }
  }

  /// Keeps the largest deviation the check measured in the phase.
  func noteDeviation(_ deviation: Double) {
    maxDeviation[phase] = max(maxDeviation[phase] ?? 0, abs(deviation))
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

  nonisolated static func format(_ value: Double) -> String { String(format: "%.3f", value) }
}

/// Forwards a source's batches to a handler set later (the simulation registers it before it is fully set up).
@MainActor
final class BatchRelay {
  var handler: ((TimelineApplyBatch) -> Void)?
}

/// Passes the list's delegate calls to the container and calls `willScroll` before the container sees a scroll.
@MainActor
final class ScrollRelay: NSObject, UICollectionViewDelegate {
  /// Read by the Objective-C runtime's forwarding, which UIKit calls on the main thread only.
  nonisolated(unsafe) weak var target: CollectionTimelineController?
  var willScroll: (() -> Void)?

  nonisolated override func responds(to selector: Selector?) -> Bool {
    super.responds(to: selector) || (target?.responds(to: selector) ?? false)
  }

  nonisolated override func forwardingTarget(for selector: Selector?) -> Any? {
    target
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    willScroll?()
    target?.scrollViewDidScroll(scrollView)
  }
}
