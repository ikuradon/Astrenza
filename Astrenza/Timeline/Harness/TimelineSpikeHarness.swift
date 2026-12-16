import QuartzCore
import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Runs spike scenarios against one list implementation and judges them with `AnchorProbe` and
/// `DeviationEvaluator`. Implementation-agnostic: it talks to the list only through `TimelineStore`
/// (mutations, restore requests, growth gate) and reads geometry only through the probe.
///
/// Results go to the status accessibility element (compact JSON, for XCUITest) and to
/// `Documents/<report name>.json` (full report, for `simctl` runs and CI artifacts).
@MainActor @Observable
final class TimelineSpikeHarness {
  let configuration: TimelineSpikeConfiguration
  /// The store of the seed being run; the screen shows its list. `nil` until the probe is attached.
  private(set) var store: TimelineStore?
  /// Changes whenever a new store is shown, so the list view is created fresh.
  private(set) var generation = 0
  var dynamicTypeSize = DynamicTypeSize.large
  /// Compact report JSON for the status accessibility element.
  private(set) var status = "{}"

  @ObservationIgnored let probe = AnchorProbe()
  @ObservationIgnored var report: SpikeRunReport
  @ObservationIgnored var started = false
  @ObservationIgnored var waiters: [FrameWaiter] = []
  @ObservationIgnored var stepTick: ((Double) -> Void)?
  @ObservationIgnored var growthPlacement = GrowthPlacement.none
  @ObservationIgnored var mutationLog: [SpikeMutationRecord] = []
  @ObservationIgnored var viewport: TimelineViewport?
  @ObservationIgnored var now = CACurrentMediaTime()
  @ObservationIgnored var faultReset: (() -> Void)?
  /// The configured fault was injected in the current seed.
  @ObservationIgnored var faultInjected = false
  /// Runs once at the next display-link frame (before its commit); used to undo a coverage fault.
  @ObservationIgnored var pendingFrameAction: (() -> Void)?
  /// The workload of the phase being measured (requested and applied mutations, requirements).
  @ObservationIgnored var currentWorkload: PhaseWorkload?
  @ObservationIgnored var batchSequence = 0
  /// Fling: the hold events of the phase being measured (`TimelineSpikeHarness+Hold`).
  @ObservationIgnored var holdRecorder: HoldRecorder?
  /// Soak: whether the list is being scrolled right now (mutations then count as concurrent).
  @ObservationIgnored var soakScrolling: (() -> Bool)?
  /// Ids of tagged mutation requests (`TimelineStore.enqueue(_:request:)`), per seed.
  @ObservationIgnored var nextRequestID = 0
  /// Scroll phases: whether a height change may apply now (resolve growth and injected growth). Closed
  /// where a batch's mutation window would meet a sample the evaluator cannot judge against an
  /// independent reference (touch-down, lift, fling onset, expected handoffs, the end of a fling).
  @ObservationIgnored var growthWindowOpen: (() -> Bool)?
  let evaluator = DeviationEvaluator()

  init(configuration: TimelineSpikeConfiguration) {
    self.configuration = configuration
    self.report = SpikeRunReport(
      implementation: configuration.implementation.rawValue, scenario: configuration.scenario.rawValue,
      mode: configuration.mode, timeScale: configuration.timeScale, interactive: configuration.interactive,
      fault: configuration.fault, plannedSeeds: configuration.seeds)
    report.phaseFilter = configuration.phases.map { $0.sorted { $0.rawValue < $1.rawValue } }
  }

  /// Starts the run once the screen is in a window.
  func attach(to window: UIWindow) {
    guard !started else { return }
    started = true
    probe.attach(to: window)
    probe.onFrame = { [weak self] link in self?.frame(link) }
    publish()
    Task { await run() }
  }

  /// Persists the implementation's reading position (scene going to the background).
  func persistReadingPosition() {
    store?.persistReadingAnchor()
  }

  // MARK: Run

  func run() async {
    _ = await wait(frames: 3)
    report.state = configuration.soak ? .soaking : .running
    publish()
    if configuration.soak {
      await runSoak()
      return
    }
    if configuration.restore {
      await runRestore()
    } else {
      for seed in configuration.seeds {
        await runSeed(seed)
      }
    }
    report.currentSeed = nil
    report.currentStep = nil
    report.state = report.seeds.contains(where: \.restorePending) ? .awaitingRelaunch : .done
    finishReport()
  }

  func runSeed(_ seed: UInt64) async {
    let startTime = CACurrentMediaTime()
    report.currentSeed = seed
    report.seeds.append(SpikeSeedReport(seed: seed))
    publish()
    faultInjected = false
    defer {
      faultReset?()
      faultReset = nil
      growthPlacement = .none
      updateSeed { $0.seconds = CACurrentMediaTime() - startTime }
      updateSeed {
        $0.passed =
          $0.setupError == nil && $0.phases.allSatisfy { $0.status != .failed && $0.status != .inconclusive }
      }
      publish(writeFile: true)
    }
    let scenario = SpikeScenario(seed: seed, kind: configuration.scenario, timeScale: configuration.timeScale)
    let store = makeStore(seed: seed)
    mutationLog = []
    batchSequence = 0
    nextRequestID = 0
    dynamicTypeSize = .large
    if let error = await waitForList(store) {
      updateSeed { $0.setupError = error }
      return
    }
    let startID = store.rows[min(scenario.startRowIndex, store.rows.count - 1)].id
    // Unmeasured setup: a lazy list can land near the row on a cold start; the jump is repeated. A lazy
    // stack can also be left without the row at all after a far jump (no marker, a blank or partial
    // region), and jumping to the same row again does not lay it out: each repeat first detours to the
    // top of the timeline.
    var setupError: String?
    for attempt in 0..<3 {
      if attempt > 0, let top = store.rows.first?.id {
        report.notes.append("seed \(seed) setup: detour to \(top.rawValue) before jump \(attempt + 1)")
        _ = await jump(store, to: TimelineAnchor(rowID: top, offset: 0))
      }
      setupError = await jump(store, to: TimelineAnchor(rowID: startID, offset: 0))
      if setupError == nil { break }
    }
    if let setupError {
      updateSeed { $0.setupError = setupError }
      return
    }
    let steps = scenario.steps.filter { configuration.phases?.contains($0.phase) ?? true }
    updateSeed { $0.plannedPhases = steps.map(\.phase) }
    for step in steps {
      report.currentStep = step.index
      publish()
      let phase = await runStep(step, store: store, seed: seed)
      updateSeed { $0.phases.append(phase) }
    }
  }

  // MARK: Store and list

  func makeStore(seed: UInt64) -> TimelineStore {
    let store = TimelineStore(
      seed: seed, timeScale: configuration.timeScale, resolvesEnabled: configuration.scenario == .full,
      persistenceScope: configuration.implementation.rawValue)
    store.growthGate = { [weak self, weak store] id in
      guard let self, let store else { return false }
      return self.allowsGrowth(id, in: store)
    }
    show(store)
    return store
  }

  func show(_ store: TimelineStore) {
    store.addApplyObserver { [weak self] batch in self?.batchApplied(batch) }
    probe.rowOrder = { [weak store] id in store?.index(of: id) }
    self.store = store
    generation += 1
  }

  /// Every applied batch: tells the probe what changed in this frame and logs the workload (F12).
  private func batchApplied(_ batch: TimelineApplyBatch) {
    let rows = batch.layoutChangedRows
    if batch.changesLayout { probe.noteLayoutChange(rows: rows) }
    probe.noteBatchApplied(requests: batch.requestIDs)
    if !batch.scrollRequests.isEmpty { probe.addIntendedScrollDelta(Double(batch.scrollDelta)) }
    if configuration.soak { countSoakMutations(batch) }
    guard batch.changesLayout || !batch.scrollRequests.isEmpty || !batch.requestIDs.isEmpty else { return }
    batchSequence += 1
    let entry = SpikeAppliedMutation(
      batch: batchSequence, frame: probe.updateIndex + 1, step: report.currentStep,
      sample: probe.isPhaseActive ? probe.activeSampleCount : nil, inserted: batch.insertedIDs.map(\.rawValue),
      removed: batch.removedIDs.map(\.rawValue),
      heightChanges: Dictionary(uniqueKeysWithValues: batch.heightChanges.map { ($0.key.rawValue, $0.value) }),
      scroll: Double(batch.scrollDelta), requests: batch.requestIDs, decelerating: isCoasting)
    currentWorkload?.applied.append(entry)
    if configuration.mode == "scenario" { updateSeed { $0.appliedMutations.append(entry) } }
  }

  func allowsGrowth(_ id: TimelineRowID, in store: TimelineStore) -> Bool {
    if let open = growthWindowOpen, !open() { return false }
    guard let top = probe.pinnedTopID, let topIndex = store.index(of: top), let rowIndex = store.index(of: id) else {
      return false
    }
    return growthPlacement.allowsGrowth(rowIndex: rowIndex, topAnchorIndex: topIndex)
  }

  /// Waits until the list has a measured viewport and shows rows. Freezes the run's viewport.
  func waitForList(_ store: TimelineStore) async -> String? {
    let ready = await wait(timeout: 10) { [probe] in
      guard store.viewport.maxY > store.viewport.minY, let window = probe.window else { return false }
      return !ProbeGeometry.rowObservations(in: window, viewport: store.viewport, order: { _ in nil })
        .filter(\.visible).isEmpty
    }
    guard ready, let window = probe.window else { return "the list showed no rows within 10 s" }
    if let viewport {
      if abs(viewport.rulerY - store.viewport.rulerY) > 0.5 {
        report.notes.append("ruler differs between seeds: \(viewport.rulerY) vs \(store.viewport.rulerY)")
      }
    } else {
      if let expected = Self.navigationBarBottom(in: window),
        abs(expected - Double(store.viewport.rulerY)) > 0.5
      {
        return "the list's ruler \(store.viewport.rulerY) is not at the navigation bar bottom \(expected)"
      }
      viewport = store.viewport
      report.viewport = [Double(store.viewport.rulerY), Double(store.viewport.minY), Double(store.viewport.maxY)]
    }
    return nil
  }

  /// Unmeasured jump through the restore API. Returns an error when the implementation does not apply it
  /// or the row is not visible afterwards (the starting geometry of every setup is validated).
  func jump(_ store: TimelineStore, to anchor: TimelineAnchor) async -> String? {
    store.requestRestore(anchor, holdsPosition: false)
    // Setup only (not measured): generous, because a far jump in a lazy list is slow on CI simulators.
    guard await wait(timeout: 15, until: { store.pendingRestore == nil }) else {
      return "the implementation did not apply a restore request within 15 s"
    }
    _ = await wait(timeout: 0.5) { false }
    let viewport = self.viewport ?? store.viewport
    let shown = await wait(timeout: 3) { [probe] in
      guard let window = probe.window else { return false }
      return ProbeGeometry.onScreen(anchor.rowID, in: window).contains {
        ProbeGeometry.isVisible($0.clipped, viewport: viewport)
      }
    }
    // Two more frames: the geometry must be at rest, not mid-correction.
    _ = await wait(frames: 2)
    if !shown, let window = probe.window {
      let rows = ProbeGeometry.rowFrames(in: window, viewport: viewport).sorted { $0.minY < $1.minY }.prefix(6)
      let all = TimelineRowMarkerRegistry.shared.markers(for: anchor.rowID)
      report.notes.append(
        "jump to \(anchor.rowID): markers \(all.count) in-window \(all.filter { $0.window != nil }.count); visible "
          + rows.map { "\($0.rowID)@\(Int($0.minY))" }.joined(separator: " "))
    }
    return shown ? nil : "row \(anchor.rowID) was not visible after a restore request"
  }

  // MARK: Frames and waiting

  func frame(_ link: CADisplayLink) {
    now = link.timestamp
    if let action = pendingFrameAction {
      pendingFrameAction = nil
      action()
    }
    stepTick?(link.timestamp)
    var ready: [(FrameWaiter, Bool)] = []
    waiters.removeAll { waiter in
      let outcome = waiter.check(link.timestamp)
      guard outcome != .waiting else { return false }
      let result = outcome == .met
      ready.append((waiter, result))
      return true
    }
    for (waiter, result) in ready { waiter.continuation.resume(returning: result) }
  }

  /// Waits until `condition` holds (checked once per frame) or `timeout` seconds pass. Returns whether
  /// the condition held.
  func wait(timeout: Double, until condition: @escaping @MainActor () -> Bool) async -> Bool {
    let deadline = CACurrentMediaTime() + timeout
    return await withCheckedContinuation { continuation in
      waiters.append(
        FrameWaiter(
          check: { now in
            if condition() { return .met }
            return now >= deadline ? .timedOut : .waiting
          }, continuation: continuation))
    }
  }

  func wait(frames: Int) async -> Bool {
    var remaining = frames
    return await wait(timeout: .infinity) {
      remaining -= 1
      return remaining <= 0
    }
  }

  // MARK: Report

  func updateSeed(_ change: (inout SpikeSeedReport) -> Void) {
    guard !report.seeds.isEmpty else { return }
    change(&report.seeds[report.seeds.count - 1])
  }

  func publish(writeFile: Bool = false) {
    report.observerOrder = probe.orderReport
    status = report.compact.json()
    if writeFile {
      SpikeReportWriter.write(
        report.json(pretty: true), name: configuration.reportName,
        copyDirectory: configuration.reportCopyDirectory)
    }
  }

  func finishReport() {
    publish(writeFile: true)
  }
}

extension TimelineSpikeHarness {
  /// Soak workload: every layout batch, and those applied while the list was scrolling.
  private func countSoakMutations(_ batch: TimelineApplyBatch) {
    guard batch.changesLayout else { return }
    let counts = [
      "batches": 1, "inserted": batch.insertedIDs.count, "gapLoads": batch.removedIDs.count,
      "heightChanges": batch.heightChanges.count,
    ]
    let scrolling = soakScrolling?() ?? false
    for (key, value) in counts {
      report.soakMutations[key, default: 0] += value
      if scrolling { report.soakMutationsWhileScrolling[key, default: 0] += value }
    }
  }

  /// A new id for a tagged mutation request.
  func makeRequestID() -> Int {
    nextRequestID += 1
    return nextRequestID
  }

  /// Bottom of the visible navigation bar in window coordinates: where every implementation's ruler must be.
  static func navigationBarBottom(in window: UIWindow) -> Double? {
    var stack: [UIView] = [window]
    while let view = stack.popLast() {
      if let bar = view as? UINavigationBar, !ProbeGeometry.isEffectivelyHidden(bar) {
        return Double(bar.convert(bar.bounds, to: window).maxY)
      }
      stack.append(contentsOf: view.subviews)
    }
    return nil
  }
}

struct FrameWaiter {
  enum Outcome {
    case waiting
    case met
    case timedOut
  }

  let check: @MainActor (Double) -> Outcome
  let continuation: CheckedContinuation<Bool, Never>
}

extension SpikePhaseReport {
  func skipping(_ reason: String) -> SpikePhaseReport {
    var copy = self
    copy.skipped = reason
    copy.status = .skipped
    return copy
  }
}

extension SpikeDynamicTypeSize {
  var swiftUI: DynamicTypeSize {
    switch self {
    case .large: .large
    case .xLarge: .xLarge
    case .xxLarge: .xxLarge
    case .xxxLarge: .xxxLarge
    case .accessibility2: .accessibility2
    }
  }
}
