import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore

// What the outbox machine hears and what it asks the shell for.
extension OutboxMachine {
  public enum Input: Hashable, Sendable {
    /// The stored entries of an earlier run.
    case restored([OutboxEntry])
    case added(OutboxEntry)
    /// Every relay of the entry (the answer to `plan`): those it has keep their state.
    case planned(EventID, [RelayURL])
    case answered(RelayURL, EventID, accepted: Bool, reason: RelayReason)
    /// The relay takes the event only from someone the user lets it know, and nobody can ask them: the account is not
    /// shown.
    case unanswerable(RelayURL, EventID, reason: RelayReason)
    /// A `send` found no socket.
    case noSocket(RelayURL, EventID)
    /// How a relay a send runs on stands: once when the send went to its session, then with every change.
    case status(RelayURL, RelayStatus.Link, asksUser: Bool)
    /// In place of a status: nobody connects to the relay before the hold is over.
    case heldBack(RelayURL, ConnectionHold)
    /// The shell closed the relay's session, whoever used it.
    case sessionClosed(RelayURL)
    /// A session is used no more, and gives its socket to a send that waits for one.
    case socketFree
    /// The app is in the foreground, or was left a moment ago, with a network path.
    case online(Bool)
    /// Try again: a failed entry starts over.
    case retry(EventID)
    /// An entry goes to these relays as well (`OutboxEntry.add`).
    case broadcast(EventID, [RelayURL])
    /// Entries the store no longer has (discarded, or deleted by a newer event): nothing of them is sent any more.
    case dropped([EventID])
    case timer
  }

  public enum Command: Hashable, Sendable {
    /// Send the entry's event on the relay's session, or open one. Without a socket: `noSocket`.
    case send(EventID, RelayURL)
    /// The pool must not send the event there any more, nor again after a reconnect.
    case withdraw(EventID, RelayURL)
    /// Find the relays of the people the entry is for: `planned`.
    case plan(EventID)
    /// Store the entry's new state.
    case save(OutboxEntry)
    /// The entry is done, with what came of it.
    case finished(OutboxEntry)
    case scheduleTimer(at: Instant)
    case cancelTimer
  }
}
