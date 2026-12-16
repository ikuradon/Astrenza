import QuartzCore
import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Scripted mutations of a phase and the setups validated before it.
extension TimelineSpikeHarness {
  // MARK: Scripted mutations

  /// Timed actions of a step, relative to the phase start. Targets resolve against the pinned top anchor;
  /// every resolved target becomes a requirement of the phase, checked through its request id: the batch
  /// that applied it, the sample that presented it, the amount, and the observed growth when the row was
  /// seen. Injected growth is gated (`growthWindowOpen`) and deferred while the gate is closed.
  func timedActions(_ step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) -> TimedActions {
    var actions = TimedActions()
    actions.gate = { [weak self] in self?.growthWindowOpen?() ?? true }
    for injection in step.injectedGrowth {
      actions.add(at: injection.offset, gated: true) { [weak self] in
        self?.inject(injection, step: step, store: store, workload: workload)
      }
    }
    if case .topInserts(let inserts) = step.action {
      for insert in inserts {
        actions.add(at: insert.offset) { [weak self] in
          self?.insertAtTop(insert, step: step, store: store, workload: workload)
        }
      }
      workload.require("every top insert applied in a sampled frame") { record in
        let inserted = workload.applied.flatMap(\.inserted)
        let sampled = Set(record.samples.flatMap(\.changedRows).map(\.rawValue))
        return inserted.count == inserts.reduce(0) { $0 + $1.count } && inserted.allSatisfy(sampled.contains)
      }
    }
    for change in step.lateExercise {
      actions.add(at: change.offset) { [weak self] in
        self?.lateChange(change, step: step, store: store, workload: workload)
      }
    }
    if let action = startAction(step, store: store, workload: workload) {
      actions.add(at: 0, action)
    }
    return actions
  }

  private func inject(_ injection: GrowthInjection, step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) {
    let label = "growth \(injection.target) +\(Int(injection.points))"
    guard let id = resolve(injection.target, in: store) else {
      workload.inconclusive.append("\(label): no eligible row")
      return
    }
    let request = makeRequestID()
    store.enqueue(.growth(id, points: injection.points), request: request)
    workload.request(
      SpikeRequestedMutation(
        step: step.index, offset: injection.offset, kind: "growth", rowID: id.rawValue, points: injection.points,
        request: request))
    var growth = GrowthRequest(request: request, row: id, points: injection.points, mustBeSeen: false)
    if case .visibleBelowTopAnchor = injection.target { growth.mustBeSeen = true }
    workload.require("\(label) on \(id.rawValue) (request \(request)) applied, presented and observed") { record in
      growth.isMet(in: record, batches: workload.applied)
    }
  }

  private func insertAtTop(_ insert: TopInsert, step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) {
    let request = makeRequestID()
    store.enqueue(.insertAtTop(count: insert.count), request: request)
    mutationLog.append(SpikeMutationRecord(kind: .insertAtTop, count: insert.count))
    workload.request(
      SpikeRequestedMutation(
        step: step.index, offset: insert.offset, kind: "insertAtTop", rowID: nil, points: Double(insert.count),
        request: request))
    workload.require("top insert of \(insert.count) (request \(request)) applied and presented") { record in
      Self.presented(request, in: record)
        && workload.applied.contains { $0.requests.contains(request) && $0.inserted.count >= insert.count }
    }
  }

  /// The request was applied in a batch presented by a sample of the phase.
  static func presented(_ request: Int, in record: ProbePhaseRecord) -> Bool {
    record.samples.contains { $0.appliedRequests.contains(request) }
  }

  /// The action a step performs once when its phase starts.
  private func startAction(_ step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) -> (() -> Void)? {
    switch step.action {
    case .gapLoad(let count):
      return { [weak self] in self?.loadGap(count: count, step: step, store: store, workload: workload) }
    case .muteAuthor(let target):
      return { [weak self] in self?.mute(target, step: step, store: store, workload: workload) }
    case .dynamicType(let size):
      return { [weak self] in self?.changeDynamicType(to: size, step: step, workload: workload) }
    default:
      return nil
    }
  }

  private func loadGap(count: Int, step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) {
    guard let gapID = store.gapID else {
      workload.inconclusive.append("no gap row")
      return
    }
    let request = makeRequestID()
    store.enqueue(.loadGap(gapID, count: count), request: request)
    mutationLog.append(SpikeMutationRecord(kind: .loadGap, count: count))
    workload.request(
      SpikeRequestedMutation(
        step: step.index, offset: 0, kind: "loadGap", rowID: gapID.rawValue, points: Double(count), request: request))
    workload.require("gap \(gapID.rawValue) (request \(request)) loaded with \(count) rows in a sampled frame") {
      record in
      Self.presented(request, in: record) && record.samples.contains { $0.changedRows.contains(gapID) }
        && workload.applied.contains { $0.requests.contains(request) && $0.inserted.count == count }
    }
  }

  private func mute(_ target: RelativeRowTarget, step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) {
    guard let id = resolve(target, in: store), let author = store.event(id)?.author.id else {
      workload.inconclusive.append("mute target \(target) not found")
      return
    }
    let request = makeRequestID()
    store.enqueue(.muteAuthor(authorID: author), request: request)
    workload.request(
      SpikeRequestedMutation(
        step: step.index, offset: 0, kind: "mute", rowID: id.rawValue, points: nil, request: request))
    workload.require("mute of \(id.rawValue)'s author (request \(request)) applied, presented and dimmed") { record in
      Self.presented(request, in: record)
        && store.rows.filter { store.event($0.id)?.author.id == author }.allSatisfy(\.state.isDimmedByMute)
    }
  }

  private func changeDynamicType(to size: SpikeDynamicTypeSize, step: ScenarioStep, workload: PhaseWorkload) {
    dynamicTypeSize = size.swiftUI
    workload.request(
      SpikeRequestedMutation(step: step.index, offset: 0, kind: "dynamicType \(size.rawValue)", rowID: nil, points: nil)
    )
    workload.require("Dynamic Type \(size.rawValue) changed an observed row height") { record in
      zip(record.samples, record.samples.dropFirst()).contains { previous, sample in
        sample.rows.contains { row in
          guard let now = sample.uniqueRow(row.rowID), let before = previous.uniqueRow(row.rowID) else { return false }
          return abs(now.height - before.height) > 0.5
        }
      }
    }
  }

  func resolve(_ target: RelativeRowTarget, in store: TimelineStore) -> TimelineRowID? {
    guard let top = probe.pinnedTopID, let topIndex = store.index(of: top) else { return nil }
    if case .visibleBelowTopAnchor(let rank) = target {
      // Rows below the top anchor whose top is inside the viewport, in store order.
      guard let window = probe.window, let viewport else { return nil }
      let candidates = ProbeGeometry.rowFrames(in: window, viewport: viewport)
        .filter { $0.minY >= Double(viewport.minY) && $0.minY < Double(viewport.maxY) - 1 }
        .compactMap { frame in store.index(of: frame.rowID).map { (index: $0, id: frame.rowID) } }
        .filter { $0.index > topIndex }
        .sorted { $0.index < $1.index }
      guard !candidates.isEmpty else { return nil }
      return candidates[rank % candidates.count].id
    }
    guard let index = target.resolve(topAnchorIndex: topIndex, rowCount: store.rows.count) else { return nil }
    return store.rows[index].id
  }

  /// How much a row's observed height grew after the first sample that applied a change to it.
  static func heightGrowth(of rowID: TimelineRowID, in record: ProbePhaseRecord) -> Double {
    guard let applied = record.samples.firstIndex(where: { $0.changedRows.contains(rowID) })
    else { return 0 }
    let before = record.samples[..<applied].compactMap { $0.observation(of: rowID)?.height }.last
    let after = record.samples[applied...].compactMap { $0.observation(of: rowID)?.height }.max()
    guard let before, let after else { return 0 }
    return after - before
  }

  // MARK: Setups (validated before the phase)

  struct SetupProblem: Error {
    let message: String
  }

  /// Gap load: the gap must lie directly above a visible surviving post, which is the top anchor. Places
  /// the post right below the gap just under the ruler and verifies the geometry before the load.
  func prepareGap(_ store: TimelineStore) async -> Result<TimelineRowID, SetupProblem> {
    guard let gapID = store.gapID, let gapIndex = store.index(of: gapID), gapIndex + 1 < store.rows.count else {
      return .failure(SetupProblem(message: "no gap row with a post below it"))
    }
    let survivor = store.rows[gapIndex + 1].id
    var problem = "not attempted"
    for _ in 0..<3 {
      if let error = await jump(store, to: TimelineAnchor(rowID: survivor, offset: CGFloat(Self.gapSurvivorOffset))) {
        problem = error
        continue
      }
      // The post is pinned as the phase's top anchor: it must be visible with its top inside the viewport
      // (within the threshold), and the gap must lie above it.
      guard let viewport, let window = probe.window, let post = ProbeGeometry.onScreen(survivor, in: window).first,
        ProbeGeometry.isVisible(post.clipped, viewport: viewport), Double(post.frame.minY) >= Double(viewport.minY) - 1,
        Double(post.frame.minY) < Double(viewport.maxY) - 1
      else {
        problem = "the post \(survivor.rawValue) below the gap is not visible at the top of the viewport"
        continue
      }
      if let gap = ProbeGeometry.onScreen(gapID, in: window).first, gap.frame.maxY > post.frame.minY + 1 {
        problem = "the gap is not above the post \(survivor.rawValue)"
        continue
      }
      let offset = Double(post.frame.minY) - Double(viewport.rulerY)
      report.notes.append(
        "gap setup: post \(survivor.rawValue) at offset \(String(format: "%.2f", offset)) below gap \(gapID.rawValue)")
      return .success(survivor)
    }
    return .failure(SetupProblem(message: "gap setup failed: \(problem)"))
  }

  /// Expand: a row that actually grows when expanded (long text or a content warning), visible below the
  /// top anchor. Scrolls (unmeasured) so the row above the next expandable row is the top anchor, then
  /// picks the target from the geometry actually shown: the first expandable row below the current top
  /// anchor, visible in the viewport. Retried up to three times.
  func prepareExpand(_ store: TimelineStore) async -> Result<TimelineRowID, SetupProblem> {
    guard let viewport, let top = probe.currentTopAnchor(viewport: viewport), let topIndex = store.index(of: top.rowID)
    else { return .failure(SetupProblem(message: "no top anchor before the expand setup")) }
    if let target = visibleExpandable(store, below: topIndex, viewport: viewport) { return .success(target) }
    var problem = "not attempted"
    var candidate = nextExpandable(store, after: topIndex)
    for _ in 0..<3 {
      // The next candidate when the row above this one is too tall to show it below the top anchor.
      guard let next = candidate else { break }
      candidate = nextExpandable(store, after: next)
      if let error = await jump(store, to: TimelineAnchor(rowID: store.rows[next - 1].id, offset: 0)) {
        problem = error
        continue
      }
      let anchor = probe.currentTopAnchor(viewport: viewport)
      problem =
        "after a jump to \(store.rows[next - 1].id.rawValue) the top anchor is "
        + "\(anchor.map { "\($0.rowID.rawValue) at \(Int($0.minY))" } ?? "none")"
      if let anchor, let index = store.index(of: anchor.rowID),
        let target = visibleExpandable(store, below: index, viewport: viewport)
      {
        return .success(target)
      }
    }
    return .failure(SetupProblem(message: "expand setup: \(problem); no expandable row visible below it"))
  }

  /// Index of the first row after `index` that grows when expanded: long text or a content warning
  /// whose revealed content is taller than the cover (a content warning over a short body shrinks when
  /// revealed). Measured with the row view at the list's width and the current text size.
  private func nextExpandable(_ store: TimelineStore, after index: Int) -> Int? {
    store.rows.indices.dropFirst(index + 1).first { candidate in
      let row = store.rows[candidate]
      guard !row.state.isExpanded, store.isExpandable(row.id) else { return false }
      return expandedGrowth(of: row) >= Self.minimumExpandGrowth
    }
  }

  /// Points an expand target must grow by (the requirement "grows the visible row" checks 1 pt).
  static let minimumExpandGrowth: CGFloat = 2

  /// Height after `.expand` minus the current height, measured off screen.
  private func expandedGrowth(of row: TimelineRowModel) -> CGFloat {
    guard let width = probe.window?.bounds.width, width > 0 else { return 0 }
    var expanded = row.state
    expanded.isExpanded = true
    expanded.isContentRevealed = true
    let measure = { (state: RowResolveState) -> CGFloat in
      let host = UIHostingController(
        rootView: TimelineRowView(row: TimelineRowModel(id: row.id, content: row.content, state: state))
          .dynamicTypeSize(self.dynamicTypeSize))
      return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
    return measure(expanded) - measure(row.state)
  }

  /// The first expandable row below the top anchor at `topIndex`, if it starts inside the viewport.
  private func visibleExpandable(_ store: TimelineStore, below topIndex: Int, viewport: TimelineViewport)
    -> TimelineRowID?
  {
    guard let index = nextExpandable(store, after: topIndex), let window = probe.window,
      let shown = ProbeGeometry.onScreen(store.rows[index].id, in: window).first,
      Double(shown.frame.minY) < Double(viewport.maxY) - 1, Double(shown.frame.minY) >= Double(viewport.minY)
    else { return nil }
    return store.rows[index].id
  }

}

/// A tagged growth request and what it must have done.
struct GrowthRequest {
  let request: Int
  let row: TimelineRowID
  let points: Double
  /// The row was visible when requested: its growth must be observed.
  var mustBeSeen: Bool

  /// Applied in a presented batch with at least `points` for `row`, and the row, when observed before and
  /// after it (always, when `mustBeSeen`), grew by at least `points - 1`.
  func isMet(in record: ProbePhaseRecord, batches: [SpikeAppliedMutation]) -> Bool {
    guard let applied = record.samples.firstIndex(where: { $0.appliedRequests.contains(request) }),
      batches.contains(where: { batch in
        batch.requests.contains(request) && (batch.heightChanges[row.rawValue].flatMap { $0 } ?? 0) >= points - 1e-9
      })
    else { return false }
    let before = record.samples[..<applied].compactMap { $0.uniqueRow(row)?.height }.last
    let after = record.samples[applied...].compactMap { $0.uniqueRow(row)?.height }.max()
    guard let before, let after else { return !mustBeSeen }
    return after - before >= points - 1
  }
}
