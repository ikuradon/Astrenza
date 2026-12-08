import AstrenzaCore
import NostrKit
import RelayCore

// Relays degraded by repeated connection failures (owner decision 2026-12-08), and lifting them again (review r1 F1).
extension SyncMachine {
  /// The relay failed once more: at `degradeAfterFailures` consecutive failures it is degraded for the cooldown, and a
  /// batched replan moves its authors, unless the failures look like our own network. A relay that fails again after
  /// its cooldown is degraded again at once. A relay whose connection opens is no longer degraded.
  mutating func noteFailures(
    _ relay: RelayURL, old: RelayStatus?, new: RelayStatus, _ output: inout [SyncCommand]
  ) {
    if new.link == .open, degraded[relay] != nil {
      // It connected: whatever failed before, it is a candidate again.
      output.append(.cancelTimer(.degraded(relay)))
      degraded[relay] = nil
      scheduleReplan(&output)
      return
    }
    if !degraded.isEmpty, ownNetworkFailing {
      // The failures turned out to be ours (review r2): relays degraded before that was visible are candidates again.
      liftDegradations(&output)
      return
    }
    guard new.failures > (old?.failures ?? 0), new.failures >= max(1, config.degradeAfterFailures),
      degraded[relay] == nil, !ownNetworkFailing, !wouldEmptyThePlan(degrading: relay)
    else { return }
    let until = now + config.degradedCooldown
    degraded[relay] = until
    output.append(.scheduleTimer(.degraded(relay), at: until))
    scheduleReplan(&output)
  }

  /// Degrading the relay would leave the plan without a relay: a plan of one relay, such as own-relays
  /// mode with a single read relay, where the outage guard cannot compare relays. Its authors have nowhere else to go,
  /// so the relay stays planned and keeps its reason to reconnect.
  func wouldEmptyThePlan(degrading relay: RelayURL) -> Bool {
    replan(unavailable: Set(degraded.keys).union([relay])).relays.isEmpty
  }

  /// The failures look like our own network, not the relays (decision 0002, "Transport"): no relay of the plan is open,
  /// and more than half of the current relays (in the plan or degraded) whose status the shell reported, at least two,
  /// are failing. Relays the plan no longer uses do not count: their sessions are closed, so their last status says
  /// nothing about now. A plan of two or more relays that are all really dead is therefore never degraded (and a plan
  /// of one relay never is, `wouldEmptyThePlan`). The pool's own outage
  /// state is not an input: it ends only when no relay fails, so one dead relay would hold it for good.
  var ownNetworkFailing: Bool {
    if plan.relays.contains(where: { statuses[$0]?.link == .open }) { return false }
    let reported = Set(plan.relays).union(degraded.keys).compactMap { statuses[$0] }
    let failing = reported.filter { $0.failures > 0 && $0.link != .open }.count
    return reported.count >= 2 && failing * 2 > reported.count
  }

  /// Every relay is a candidate again (the path came back, the app came to the foreground, or a resume): one replan.
  mutating func liftDegradations(_ output: inout [SyncCommand]) {
    guard !degraded.isEmpty else { return }
    for relay in degraded.keys.sorted() { output.append(.cancelTimer(.degraded(relay))) }
    degraded = [:]
    guard account != nil else { return }
    let newPlan = replan()
    if newPlan != plan { apply(newPlan, &output) }
  }

  mutating func cooldownEnded(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard degraded.removeValue(forKey: relay) != nil else { return }
    scheduleReplan(&output)
  }

  /// One replan for every relay degraded or restored within the tick.
  mutating func scheduleReplan(_ output: inout [SyncCommand]) {
    guard !replanScheduled else { return }
    replanScheduled = true
    output.append(.scheduleTimer(.replan, at: now + config.replanTick))
  }

  mutating func batchedReplan(_ output: inout [SyncCommand]) {
    guard replanScheduled else { return }
    replanScheduled = false
    guard account != nil else { return }
    let newPlan = replan()
    // Another replan (a relay that cannot serve, or became usable) may have taken the change already.
    if newPlan != plan { apply(newPlan, &output) }
  }
}
