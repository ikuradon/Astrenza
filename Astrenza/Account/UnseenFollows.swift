import NostrKit
import Observation
import RelayCore
import Sync

/// The follows of whom the account's own read relays have nothing of the last 30 days: whom "My relays only" leaves out
/// (docs/spec.md, "Relays and data"). The settings count them, the relay diagnostics list them.
@MainActor @Observable
final class UnseenFollows {
  /// Nil until every relay answered.
  private(set) var people: [PublicKey]?
  private(set) var isAsking = false
  @ObservationIgnored private var asked: Question?

  /// One answer holds for these relays and as many follows, on one run of the sync.
  private struct Question: Equatable {
    let sync: ObjectIdentifier
    let relays: [RelayURL]
    let follows: Int
  }

  /// Asks the relays, unless they said it already or are being asked. The question goes on when the screen closes.
  func look(with sync: any AccountSync, account: AccountSummary) {
    let question = Question(
      sync: ObjectIdentifier(sync), relays: account.ownReadRelays, follows: account.followCount)
    if asked == question, isAsking || people != nil { return }
    (asked, isAsking) = (question, true)
    Task {
      let found = await sync.unseenFollows()
      guard asked == question else { return }
      (people, isAsking) = (found, false)
    }
  }
}
