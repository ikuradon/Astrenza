import NostrKit
import RelayCore
import SyncCore

// The outbox of an account that is not shown (decision 0002, "Outbox"): the same machine and sends, without discovery,
// a home sync or anybody to ask.
extension Sync {
  /// Sends what an earlier run left, and returns once nothing is left that this one could send, or at once after
  /// `stop()`. What no relay took stays for the user, and what a relay takes only after a question to them waits for a
  /// sync that can ask. Offline and in the background it waits.
  ///
  /// For a sync that never discovers nor starts Home. It connects to the relays the events go to and, for the relay
  /// lists the store lacks, to the index relays. Its own relays come from the stored relay list; set the signer first,
  /// or a relay that wants AUTH is left to the next run.
  public func sendOutbox() async {
    try? await outboxCall { .sendAll(call: $0) }
  }

  /// Everything the last input led to is stored by now: a caller that stops the sync loses nothing.
  func answerSenders() {
    guard !outbox.hasWork else { return }
    let calls = outboxWork.senders
    outboxWork.senders = []
    for call in calls { answer(call) }
  }

  /// A relay answered a send. `auth-required` is final only where the user said no or could have been asked
  /// (`OutboxMachine`).
  func outboxAnswered(_ relay: RelayURL, _ id: EventID, accepted: Bool, reason: RelayReason) async {
    let needsUser =
      outboxWork.isUnattended && !accepted && reason.prefix == .authRequired && authAnswer(for: relay) != .deny
    await feedOutbox(
      needsUser
        ? .unanswerable(relay, id, reason: reason) : .answered(relay, id, accepted: accepted, reason: reason))
  }
}
