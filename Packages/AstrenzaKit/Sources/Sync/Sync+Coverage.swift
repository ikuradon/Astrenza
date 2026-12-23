import NostrKit
import RelayCore
import StoreCore
import SyncCore

// The sync machine's coverage writes: a claim counts in the machine only once written (`coverageRecorded`).
extension Sync {
  /// The machine's coverage writes.
  func executeCoverage(_ command: SyncCommand) {
    switch command {
    case .recordFilterShape(let relay, let shape):
      recordCoverage { try store.recordFilterShape(shape, relay: relay, account: account) }
    case .recordCompleted(let interval):
      // Confirmed: the machine's coverage takes it only once written.
      if recordCoverage({ try store.recordCompleted(interval, account: account) }) {
        inbox.append(.sync(.coverageRecorded(interval)))
      }
    case .withdrawCoverage(let interval):
      recordCoverage { try store.withdrawCompleted(interval, account: account) }
    default: break
    }
  }

  /// A coverage write; a failure is noted, and whether it succeeded returned.
  @discardableResult func recordCoverage(_ write: () throws -> Void) -> Bool {
    do {
      try write()
      return true
    } catch {
      note(.coverageStoreFailed("\(error)"))
      return false
    }
  }
}

extension Sync.Work {
  var isCoverageRecorded: Bool {
    if case .sync(.coverageRecorded) = self { true } else { false }
  }
}
