import QuartzCore
import SwiftUI
import TimelineSpikeKit
import UIKit

/// What a phase asked for and what it must have exercised (F7, F12).
@MainActor
final class PhaseWorkload {
  struct Requirement {
    let name: String
    let check: @MainActor (ProbePhaseRecord) -> Bool
  }

  let step: Int
  private(set) var requested: [SpikeRequestedMutation] = []
  private(set) var requirements: [Requirement] = []
  /// Batches applied while the phase ran.
  var applied: [SpikeAppliedMutation] = []
  var inconclusive: [String] = []
  var failures: [String] = []

  init(step: Int) {
    self.step = step
  }

  func request(_ mutation: SpikeRequestedMutation) {
    requested.append(mutation)
  }

  func require(_ name: String, _ check: @escaping @MainActor (ProbePhaseRecord) -> Bool) {
    requirements.append(Requirement(name: name, check: check))
  }
}

/// Actions at offsets (seconds) from a phase start, fired in order from the per-frame tick. A gated
/// action that is due while `gate` is closed is deferred until the gate opens.
struct TimedActions {
  private struct Action {
    let offset: Double
    let gated: Bool
    let run: () -> Void
  }

  private var pending: [Action] = []
  /// Whether gated actions may fire now; `nil` = always.
  var gate: (() -> Bool)?

  var isEmpty: Bool { pending.isEmpty }
  var pendingCount: Int { pending.count }
  var gatedPendingCount: Int { pending.filter(\.gated).count }

  mutating func add(at offset: Double, gated: Bool = false, _ run: @escaping () -> Void) {
    pending.append(Action(offset: offset, gated: gated, run: run))
    pending.sort { $0.offset < $1.offset }
  }

  /// Fires every due action whose gate is open; returns the offsets fired.
  @discardableResult
  mutating func fire(elapsed: Double) -> [Double] {
    guard pending.first.map({ $0.offset <= elapsed }) == true else { return [] }
    let open = gate?() ?? true
    var fired: [Double] = []
    var index = 0
    while index < pending.count, pending[index].offset <= elapsed {
      let action = pending[index]
      guard open || !action.gated else {
        index += 1
        continue
      }
      pending.remove(at: index)
      action.run()
      fired.append(action.offset)
    }
    return fired
  }

  /// Drops the gated actions still pending; returns how many.
  mutating func dropGated() -> Int {
    let count = gatedPendingCount
    pending.removeAll(where: \.gated)
    return count
  }
}

/// Scripted scroll through the shared contract (`TimelineStore.requestScroll(by:)`): one request per
/// display-link tick, in whole device pixels. The probe takes the intended deltas from the applied batches.
@MainActor
final class ScriptedScroller {
  let deltas: [Double]
  private let scale: Double
  private let store: TimelineStore
  private var tick = 0
  private var exactTotal = 0.0
  private(set) var requestIDs: [Int] = []

  init(deltas: [Double], scale: Double, store: TimelineStore) {
    self.deltas = deltas
    self.scale = scale
    self.store = store
  }

  /// Every request was sent and delivered in a batch.
  var isFinished: Bool {
    tick >= deltas.count && requestIDs.allSatisfy(store.deliveredScrollIDs.contains)
  }

  func step() {
    guard tick < deltas.count else { return }
    let previous = aligned(exactTotal)
    exactTotal += deltas[tick]
    let delta = aligned(exactTotal) - previous
    tick += 1
    guard delta != 0 else { return }
    requestIDs.append(store.requestScroll(by: CGFloat(delta)))
  }

  private func aligned(_ value: Double) -> Double {
    (value * scale).rounded() / scale
  }
}
