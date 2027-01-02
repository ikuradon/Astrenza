import AstrenzaCore
import NostrKit
import RelayCore
import Store
import StoreCore
import SyncCore
import Synchronization

/// What waits for the retention slot, and what the clean-up that runs did so far.
struct RetentionWork {
  /// A step of a clean-up, and who waits for what it did.
  struct Call {
    let policy: @Sendable () async -> RetentionPolicy?
    let answer: AsyncStream<RetentionReport?>.Continuation
    private let wait = Wait()

    var isGivenUp: Bool { wait.isOver.withLock { $0 } }

    /// Counts at once, wherever it is called: the app was left, and the slot may open before this sync has its turn.
    func giveUp() { wait.isOver.withLock { $0 = true } }

    init(policy: @escaping @Sendable () async -> RetentionPolicy?, answer: AsyncStream<RetentionReport?>.Continuation) {
      (self.policy, self.answer) = (policy, answer)
    }
  }

  final class Wait: Sendable {
    let isOver = Mutex(false)
  }

  /// The policy of a step nobody waits for (`requestRetention`).
  var policy: RetentionPolicy?
  /// A step was asked for and has not run.
  var isWanted = false
  /// The machine asked for retention in the input being handled: it runs once that input's commands ran.
  var isDue = false
  var calls: [Call] = []
  /// The steps before the last one: the diagnostics have one line for a clean-up, not one for each step.
  var evicted = 0
  var shrunkCoverage = 0
}

// Retention: eviction in a slot of the input queue in which no machine pages (decision 0002).
extension Sync {
  /// One step of a clean-up (docs/spec.md, "Storage"), once no range is paging; it returns what the step did. `policy` is
  /// asked for in the slot, right before the step, so that it knows the reading place of now and not the one of when the
  /// step was asked for. `nil`: there was none, the store failed, the sync stopped, or the task was cancelled, and then a
  /// step that had not begun deletes nothing later.
  public func cleanUp(_ policy: @escaping @Sendable () async -> RetentionPolicy?) async -> RetentionReport? {
    guard !stopped else { return nil }
    let (answers, answer) = AsyncStream.makeStream(of: RetentionReport?.self)
    let call = RetentionWork.Call(policy: policy, answer: answer)
    return await withTaskCancellationHandler {
      retention.calls.append(call)
      retention.isWanted = true
      await enqueue(.sync(.requestRetention))
      for await report in answers { return report }
      return nil
    } onCancel: {
      call.giveUp()
    }
  }

  /// Asks for one step with this policy: it runs once no range is paging.
  func requestRetention(_ policy: RetentionPolicy) async {
    (retention.policy, retention.isWanted) = (policy, true)
    await enqueue(.sync(.requestRetention))
  }

  /// The sync stops: nothing more is deleted.
  func endCleanUps() {
    for call in retention.calls { call.answer.finish() }
    retention.calls = []
  }

  /// Runs once no machine pages.
  func runRetentionIfDue() async {
    guard retention.isDue, !stopped, side?.machine == nil || side?.retentionReady == true else { return }
    (retention.isDue, retention.isWanted) = (false, false)
    side?.retentionReady = false
    retention.calls.removeAll(where: \.isGivenUp)
    let call = retention.calls.isEmpty ? nil : retention.calls.removeFirst()
    let policy = if let call { await call.policy() } else { retention.policy }
    let report = await runRetention(call?.isGivenUp == true ? nil : policy)
    call?.answer.yield(report)
    call?.answer.finish()
    let through = report?.through ?? .min
    if let depth = side?.shownDownTo, through >= depth { side?.shownDownTo = through + 1 }
    if !stopped, side?.machine != nil, let coverage = sideRoutes()?.coverage {
      await feedSide(.retentionFinished(undecodableShapes: [], coverage: coverage, through: through))
    }
    guard !stopped, !retention.calls.isEmpty else { return }
    retention.isWanted = true
    inbox.append(.sync(.requestRetention))
  }

  /// The retention slot, after the commands of the input that opened it: eviction under the requested policy with the
  /// coverage read back in its transaction, fed to the machine (`retentionFinished`) as soon as that call returns and
  /// before any other input, so the machine never holds coverage over evicted events. The `event_seen` sweep follows the
  /// last step as its own store call. Coverage writes still queued are taken first: the read back already holds them.
  /// Returns what the step did; nil when it did not run.
  private func runRetention(_ policy: RetentionPolicy?) async -> RetentionReport? {
    let queued = inbox.filter(\.isCoverageRecorded)
    inbox.removeAll(where: \.isCoverageRecorded)
    for case .sync(let input) in queued { await feedSync(input) }
    guard let machine else { return nil }
    guard var policy else {
      await feedSync(.retentionFinished(undecodableShapes: [], coverage: machine.coverage, through: .min))
      return nil
    }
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
      let coverage = self.machine?.coverage ?? machine.coverage
      await feedSync(.retentionFinished(undecodableShapes: [], coverage: coverage, through: .min))
      return nil
    }
    let report = outcome.report
    guard !stopped else { return report }
    noteUnreadable(outcome.unreadable)
    await feedSync(
      .retentionFinished(
        undecodableShapes: report.undecodableShapes, coverage: outcome.coverage, through: report.through ?? .min))
    retention.evicted += report.evicted.count
    retention.shrunkCoverage += report.shrunkCoverage
    guard report.isDone else { return report }
    inbox.append(.sweep(evicted: retention.evicted, shrunkCoverage: retention.shrunkCoverage))
    (retention.evicted, retention.shrunkCoverage) = (0, 0)
    return report
  }

  /// The `event_seen` sweep after a clean-up (bounded; the next one goes on), then its note.
  func sweep(evicted: Int, shrunkCoverage: Int) async {
    var swept = 0
    switch await writer.sweep() {
    case .success(let count): swept = count
    case .failure(let failure): note(.retentionFailed("event_seen sweep: \(failure.description)"))
    }
    note(.retention(evicted: evicted, shrunkCoverage: shrunkCoverage, sweptRelayRecords: swept))
  }
}
