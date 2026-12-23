import AstrenzaCore
import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore

// Retention: eviction in a slot of the input queue in which no machine pages (decision 0002).
extension Sync {
  /// Runs once no machine pages.
  func runRetentionIfDue() async {
    guard retentionDue, !stopped, side?.machine == nil || side?.retentionReady == true else { return }
    (retentionDue, retentionWanted) = (false, false)
    side?.retentionReady = false
    await runRetention()
    guard !stopped, side?.machine != nil, let coverage = sideRoutes()?.coverage else { return }
    await feedSide(.retentionFinished(undecodableShapes: [], coverage: coverage))
  }

  /// The retention slot, after the commands of the input that opened it: eviction under the requested policy with the
  /// coverage read back in its transaction, fed to the machine (`retentionFinished`) as soon as that call returns and
  /// before any other input, so the machine never holds coverage over evicted events. The `event_seen` sweep follows
  /// as its own store call. Coverage writes still queued are taken first: the read back already holds them.
  private func runRetention() async {
    let queued = inbox.filter(\.isCoverageRecorded)
    inbox.removeAll(where: \.isCoverageRecorded)
    for case .sync(let input) in queued { await feedSync(input) }
    guard let machine else { return }
    var policy = retentionPolicy ?? RetentionPolicy(before: Int64.min, accounts: [])
    // Whatever the policy names, the account keeps what it wrote, and the reactions, reposts and deletions its screens
    // show as its own (`OwnActivity`).
    policy.accounts.insert(account)
    let relays = Set(machine.routes.values.flatMap(\.relays)).union(machine.ownReadRelays).union(machine.plan.relays)
    let outcome: StoreWriter.EvictionOutcome
    do {
      outcome = try await writer.evict(policy, account: account, relays: relays.sorted(), kinds: machine.config.kinds)
    } catch {
      note(.retentionFailed("\(error)"))
      // The eviction's transaction failed: nothing changed, and the machine keeps the coverage it holds.
      await feedSync(.retentionFinished(undecodableShapes: [], coverage: self.machine?.coverage ?? machine.coverage))
      return
    }
    guard !stopped else { return }
    noteUnreadable(outcome.unreadable)
    await feedSync(
      .retentionFinished(undecodableShapes: outcome.report.undecodableShapes, coverage: outcome.coverage))
    inbox.append(.sweep(evicted: outcome.report.evicted.count, shrunkCoverage: outcome.report.shrunkCoverage))
  }

  /// The slot's `event_seen` sweep (bounded; the next slot goes on), then the slot's note.
  func sweep(evicted: Int, shrunkCoverage: Int) async {
    var swept = 0
    switch await writer.sweep() {
    case .success(let count): swept = count
    case .failure(let failure): note(.retentionFailed("event_seen sweep: \(failure.description)"))
    }
    note(.retention(evicted: evicted, shrunkCoverage: shrunkCoverage, sweptRelayRecords: swept))
  }
}
