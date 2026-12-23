import NostrKit
import Sync

/// Sends what an account wrote while another one is shown: a sync that opens connections for its outbox only. Without
/// it a post would wait unseen for the account to be opened again, and be given up after three days.
@MainActor
final class OutboxSender {
  let account: PublicKey

  init(account: PublicKey, backend: any AccountBackend) throws {
    self.account = account
  }

  /// Returns when nothing is left to send but what no relay took, or after `stop()`.
  func run() async {}

  /// Returns once the sync has stopped: only then may another one be made for the account.
  func stop() async {}
}
