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
    guard new.failures > (old?.failures ?? 0), new.failures >= max(1, config.degradeAfterFailures),
      degraded[relay] == nil, !ownNetworkFailing
    else { return }
    let until = now + config.degradedCooldown
    degraded[relay] = until
    output.append(.scheduleTimer(.degraded(relay), at: until))
    scheduleReplan(&output)
  }

  /// The failures look like our own network, not the relays (decision 0002, "Transport"): the pool says so, or more
  /// than half of the relays whose status the shell reported (at least two) are failing.
  var ownNetworkFailing: Bool {
    if poolOutage { return true }
    let failing = statuses.values.filter { $0.failures > 0 && $0.link != .open }.count
    return statuses.count >= 2 && failing * 2 > statuses.count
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
