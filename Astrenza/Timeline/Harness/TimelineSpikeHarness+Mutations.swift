import QuartzCore
import SwiftUI
import TimelineSpikeKit
import UIKit

/// Scripted mutations of a phase and the setups validated before it.
extension TimelineSpikeHarness {
  // MARK: Scripted mutations

  /// Timed actions of a step, relative to the phase start. Targets resolve against the pinned top anchor;
  /// every resolved target becomes a requirement of the phase.
  func timedActions(_ step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) -> TimedActions {
    var actions = TimedActions()
    for injection in step.injectedGrowth {
      actions.add(at: injection.offset) { [weak self] in
        guard let self else { return }
        let label = "growth \(injection.target) +\(Int(injection.points))"
        guard let id = self.resolve(injection.target, in: store) else {
          workload.inconclusive.append("\(label): no eligible row")
          return
        }
        store.enqueue(.growth(id, points: injection.points))
        workload.request(
          SpikeRequestedMutation(
            step: step.index, offset: injection.offset, kind: "growth", rowID: id.rawValue, points: injection.points))
        if case .visibleBelowTopAnchor = injection.target {
          workload.require("\(label) on visible row \(id.rawValue) observed") { record in
            Self.heightGrowth(of: id, in: record) >= injection.points - 1
          }
        } else {
          workload.require("\(label) on \(id.rawValue) applied in a sampled frame") { record in
            record.samples.contains { $0.changedRows.contains(id) }
          }
        }
      }
    }
    if case .topInserts(let inserts) = step.action {
      for insert in inserts {
        actions.add(at: insert.offset) { [weak self] in
          store.enqueue(.insertAtTop(count: insert.count))
          self?.mutationLog.append(SpikeMutationRecord(kind: .insertAtTop, count: insert.count))
          workload.request(
            SpikeRequestedMutation(
              step: step.index, offset: insert.offset, kind: "insertAtTop", rowID: nil, points: Double(insert.count)))
        }
      }
      workload.require("every top insert applied in a sampled frame") { record in
        let inserted = workload.applied.flatMap(\.inserted)
        let sampled = Set(record.samples.flatMap(\.changedRows).map(\.rawValue))
        return inserted.count == inserts.reduce(0) { $0 + $1.count } && inserted.allSatisfy(sampled.contains)
      }
    }
    if let action = startAction(step, store: store, workload: workload) {
      actions.add(at: 0, action)
    }
    return actions
  }

  /// The action a step performs once when its phase starts.
  private func startAction(_ step: ScenarioStep, store: TimelineStore, workload: PhaseWorkload) -> (() -> Void)? {
    switch step.action {
    case .gapLoad(let count):
      return { [weak self] in
        guard let gapID = store.gapID else {
          workload.inconclusive.append("no gap row")
          return
        }
        store.enqueue(.loadGap(gapID, count: count))
        self?.mutationLog.append(SpikeMutationRecord(kind: .loadGap, count: count))
        workload.request(
          SpikeRequestedMutation(
            step: step.index, offset: 0, kind: "loadGap", rowID: gapID.rawValue, points: Double(count)))
        workload.require("gap \(gapID.rawValue) loaded in a sampled frame") { record in
          record.samples.contains { $0.changedRows.contains(gapID) }
        }
      }
    case .muteAuthor(let target):
      return { [weak self] in
        guard let id = self?.resolve(target, in: store), let row = store.row(id) else {
          workload.inconclusive.append("mute target \(target) not found")
          return
        }
        store.enqueue(.muteAuthor(authorID: row.event.author.id))
        workload.request(
          SpikeRequestedMutation(step: step.index, offset: 0, kind: "mute", rowID: id.rawValue, points: nil))
      }
    case .dynamicType(let size):
      return { [weak self] in
        self?.dynamicTypeSize = size.swiftUI
        workload.request(
          SpikeRequestedMutation(
            step: step.index, offset: 0, kind: "dynamicType \(size.rawValue)", rowID: nil, points: nil))
      }
    default:
      return nil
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
      guard let viewport, let top = probe.currentTopAnchor(viewport: viewport) else {
        problem = "no top anchor after the gap setup"
        continue
      }
      guard top.rowID == survivor else {
        problem = "top anchor is \(top.rowID.rawValue), not the post \(survivor.rawValue) below the gap"
        continue
      }
      if let window = probe.window, let gap = ProbeGeometry.onScreen(gapID, in: window).first,
        Double(gap.frame.maxY) > top.minY + 1
      {
        problem = "the gap is not above the post \(survivor.rawValue)"
        continue
      }
      report.notes.append(
        "gap setup: post \(survivor.rawValue) at offset \(String(format: "%.2f", top.offset)) below gap \(gapID.rawValue)"
      )
      return .success(survivor)
    }
    return .failure(SetupProblem(message: "gap setup failed: \(problem)"))
  }

  /// Expand: a row that actually grows when expanded (long text or a content warning), visible below the
  /// top anchor. Scrolls (unmeasured, validated) so the row right above the target is the top anchor.
  func prepareExpand(_ store: TimelineStore) async -> Result<TimelineRowID, SetupProblem> {
    guard let viewport, let top = probe.currentTopAnchor(viewport: viewport), let topIndex = store.index(of: top.rowID)
    else { return .failure(SetupProblem(message: "no top anchor before the expand setup")) }
    let eligible = store.rows.indices.dropFirst(topIndex + 1).first { index in
      let row = store.rows[index]
      return !row.state.isExpanded && (row.event.body.isLong || row.event.contentWarning != nil)
    }
    guard let targetIndex = eligible else {
      return .failure(SetupProblem(message: "no expandable row below the anchor"))
    }
    let target = store.rows[targetIndex].id
    let above = store.rows[targetIndex - 1].id
    if let error = await jump(store, to: TimelineAnchor(rowID: above, offset: 0)) {
      return .failure(SetupProblem(message: "expand setup: \(error)"))
    }
    guard let anchor = probe.currentTopAnchor(viewport: viewport), let anchorIndex = store.index(of: anchor.rowID),
      anchorIndex < targetIndex, let window = probe.window,
      let shown = ProbeGeometry.onScreen(target, in: window).first,
      Double(shown.frame.minY) < Double(viewport.maxY) - 1, Double(shown.frame.minY) >= Double(viewport.minY)
    else {
      return .failure(SetupProblem(message: "expand target \(target.rawValue) is not visible below the top anchor"))
    }
    return .success(target)
  }
}
