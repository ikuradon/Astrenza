import AstrenzaCore
import NostrKit
import RelayCore

// Relays degraded by repeated connection failures (owner decision 2026-12-08), and lifting them again (review r1 F1).
extension SyncMachine {
  /// A closed session's status goes: kept, it would count the relay as open in a plan's ties (the first plan's ties
  /// included, after discovery closed its sessions) and in a query's relay pick. A relay the home sync reads keeps it:
  /// the shell closes such a session only to replace it (`sessionReplaced`), and the new session's statuses follow
  /// from the old one's. So does a degraded relay, which left the plan: the outage guard counts its failing status
  /// (`ownNetworkFailing`), and without it a network lost one relay at a time would leave it degraded.
  mutating func sessionClosed(_ relay: RelayURL) {
    forgetLateRequests(on: relay)
    guard relays[relay] == nil, degraded[relay] == nil else { return }
    statuses[relay] = nil
  }

  /// The relay failed once more: at `degradeAfterFailures` consecutive failures it is degraded for the cooldown, and a
  /// batched replan moves its authors, unless the failures look like our own network. A relay that fails again after
  /// its cooldown is degraded again at once. A relay whose connection opens is no longer degraded.
  mutating func noteFailures(
    _ relay: RelayURL, old: RelayStatus?, new: RelayStatus, _ output: inout [SyncCommand]
  ) {
    if let base = failureBase[relay], new.failures < base {
      // The count was reset (a healthy connection, or a new session): it starts from zero anyway.
      failureBase[relay] = nil
    }
    if new.link == .open {
      failedAfterCooldown.remove(relay)
      // Authors listed as unreachable that this relay reads are gaps again once it connects.
      noteUnreachable()
    }
    if new.link == .open, degraded[relay] != nil {
      // It connected: whatever failed before, it is a candidate again.
      output.append(.cancelTimer(.degraded(relay)))
      degraded[relay] = nil
      scheduleReplan(&output)
      return
    }
    if old?.link == .open, waitsForNextLook(relay) {
      // It closed a connection nothing was asked on any more.
      failureBase[relay] = new.failures
      return
    }
    if ownNetworkFailing {
      // The failures are ours: relays degraded before that was visible are candidates again, and every count starts
      // afresh, so a relay that answers later than the others is not degraded for failures of the outage.
      liftDegradations(&output)
      return
    }
    // After a cooldown, a relay that has not opened since is degraded again at its first failure, also in a new
    // session (the shell closed the old one when the relay left the plan, so the count started at zero).
    let counted = new.failures - (failureBase[relay] ?? 0)
    guard new.failures > (old?.failures ?? 0),
      counted >= max(1, config.degradeAfterFailures) || failedAfterCooldown.contains(relay),
      degraded[relay] == nil, !wouldEmptyThePlan(degrading: relay)
    else { return }
    failedAfterCooldown.remove(relay)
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
  /// state is not an input: it is for the line on the screen, so it waits some seconds before it begins, and it counts
  /// relays the plan does not use.
  var ownNetworkFailing: Bool {
    if plan.relays.contains(where: { statuses[$0]?.link == .open }) { return false }
    let reported = Set(plan.relays).union(degraded.keys).filter { statuses[$0] != nil }
    let failing = reported.count { relay in
      guard let status = statuses[relay], !isResting(relay) else { return false }
      return status.failures > 0 && status.link != .open
    }
    return reported.count >= 2 && failing * 2 > reported.count
  }

  /// Every relay is a candidate again (the path came back, the app came to the foreground, a resume, or the failures
  /// turned out to be our network's): one replan. The failures counted so far were not the relays' fault, so every
  /// relay's count starts afresh: it is degraded only after `degradeAfterFailures` more.
  mutating func liftDegradations(_ output: inout [SyncCommand]) {
    for (relay, status) in statuses { failureBase[relay] = status.failures }
    failedAfterCooldown = []
    guard !degraded.isEmpty else { return }
    for relay in degraded.keys.sorted() { output.append(.cancelTimer(.degraded(relay))) }
    degraded = [:]
    guard account != nil else { return }
    let newPlan = replan()
    if newPlan != plan { apply(newPlan, &output) }
  }

  mutating func cooldownEnded(_ relay: RelayURL, _ output: inout [SyncCommand]) {
    guard degraded.removeValue(forKey: relay) != nil else { return }
    failedAfterCooldown.insert(relay)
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
