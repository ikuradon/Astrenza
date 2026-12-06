import QuartzCore
import SwiftUI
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
  let evaluator = DeviationEvaluator()

  init(configuration: TimelineSpikeConfiguration) {
    self.configuration = configuration
    self.report = SpikeRunReport(
      implementation: configuration.implementation.rawValue, scenario: configuration.scenario.rawValue,
      mode: configuration.mode, timeScale: configuration.timeScale, interactive: configuration.interactive,
      fault: configuration.fault, plannedSeeds: configuration.seeds)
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
      updateSeed { $0.passed = $0.setupError == nil && $0.phases.allSatisfy { $0.status != .failed } }
      publish(writeFile: true)
    }
    let scenario = SpikeScenario(seed: seed, kind: configuration.scenario, timeScale: configuration.timeScale)
    let store = makeStore(seed: seed)
    mutationLog = []
    dynamicTypeSize = .large
    if let error = await waitForList(store) {
      updateSeed { $0.setupError = error }
      return
    }
    let startID = store.rows[min(scenario.startRowIndex, store.rows.count - 1)].id
    if let error = await jump(store, to: TimelineAnchor(rowID: startID, offset: 0)) {
      updateSeed { $0.setupError = error }
      return
    }
    for step in scenario.steps where configuration.phases?.contains(step.phase) ?? true {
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
    store.addApplyObserver { [weak self] batch in
      if batch.changesLayout { self?.probe.noteHeightChange() }
    }
    self.store = store
    generation += 1
  }

  func allowsGrowth(_ id: TimelineRowID, in store: TimelineStore) -> Bool {
    guard let top = probe.pinnedTopID, let topIndex = store.index(of: top), let rowIndex = store.index(of: id) else {
      return false
    }
    return growthPlacement.allowsGrowth(rowIndex: rowIndex, topAnchorIndex: topIndex)
  }

  /// Waits until the list has a measured viewport and shows rows. Freezes the run's viewport.
  func waitForList(_ store: TimelineStore) async -> String? {
    let ready = await wait(timeout: 10) { [probe] in
      guard store.viewport.maxY > store.viewport.minY, let window = probe.window else { return false }
      return !ProbeGeometry.rowFrames(in: window).isEmpty
    }
    guard ready else { return "the list showed no rows within 10 s" }
    if let viewport {
      if abs(viewport.rulerY - store.viewport.rulerY) > 0.5 {
        report.notes.append("ruler differs between seeds: \(viewport.rulerY) vs \(store.viewport.rulerY)")
      }
    } else {
      if let window = probe.window, let expected = Self.navigationBarBottom(in: window),
        abs(expected - Double(store.viewport.rulerY)) > 0.5
      {
        return "the list's ruler \(store.viewport.rulerY) is not at the navigation bar bottom \(expected)"
      }
      viewport = store.viewport
      report.viewport = [Double(store.viewport.rulerY), Double(store.viewport.minY), Double(store.viewport.maxY)]
    }
    return nil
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

  /// Unmeasured jump through the restore API. Returns an error when the implementation does not apply it.
  func jump(_ store: TimelineStore, to anchor: TimelineAnchor) async -> String? {
    store.requestRestore(anchor)
    // Setup only (not measured): generous, because a far jump in a lazy list is slow on CI simulators.
    guard await wait(timeout: 15, until: { store.pendingRestore == nil }) else {
      return "the implementation did not apply a restore request within 15 s"
    }
    _ = await wait(timeout: 0.5) { false }
    let shown = await wait(timeout: 3) { [probe] in
      guard let window = probe.window else { return false }
      return !ProbeGeometry.shownMarkers(for: anchor.rowID, in: window).isEmpty
    }
    if !shown, let window = probe.window {
      let rows = ProbeGeometry.rowFrames(in: window).sorted { $0.minY < $1.minY }.prefix(6)
      let all = TimelineRowMarkerRegistry.shared.markers(for: anchor.rowID)
      report.notes.append(
        "jump to \(anchor.rowID): markers \(all.count) in-window \(all.filter { $0.window != nil }.count); visible "
          + rows.map { "\($0.rowID)@\(Int($0.minY))" }.joined(separator: " "))
    }
    return shown ? nil : "row \(anchor.rowID) was not shown after a restore request"
  }

  // MARK: Frames and waiting

  func frame(_ link: CADisplayLink) {
    now = link.timestamp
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
