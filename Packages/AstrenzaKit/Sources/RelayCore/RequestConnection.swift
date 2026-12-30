import AstrenzaCore
import NostrKit

// The connection going away, and the messages held for AUTH.
extension RequestMachine {
  // What an event ends with, behind `error:`, when its relay said nothing. The outbox keeps these words, so they stay as
  // they are: by them a screen tells the app's own from a relay's.
  public static let unreachedWords = "the relay could not be reached"
  public static let closedForGoodWords = "relay closed for good"
  public static let cutOffWords = "the connection closed before the relay answered"
  public static let unansweredWords = "the relay did not answer"

  mutating func connection(_ input: RequestInput, _ commands: inout [RequestCommand]) {
    switch input {
    case .connected: connected = true
    case .disconnected: disconnected(&commands)
    // An event waits: nothing was tried, so nothing failed.
    case .connectionHeld: endFetches(&commands)
    case .connectAttemptFailed:
      endFetches(&commands)
      for publish in publishes.values.sorted(by: { $0.sequence < $1.sequence }) {
        publishFailed(publish.event.id, RelayReason("error: \(Self.unreachedWords)"), &commands)
      }
    default:
      closedForGood = true
      if connected { disconnected(&commands) }
      for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence }) {
        end(subscription.id, .interrupted, &commands)
      }
      for publish in publishes.values.sorted(by: { $0.sequence < $1.sequence }) {
        commands.append(
          .published(publish.event.id, accepted: false, reason: RelayReason("error: \(Self.closedForGoodWords)")))
      }
      publishes = [:]
    }
  }

  /// Fetches that wait for a connection cannot be sent now; their callers decide whether to ask again. Streams wait.
  private mutating func endFetches(_ commands: inout [RequestCommand]) {
    for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence })
    where subscription.mode == .fetch {
      end(subscription.id, .interrupted, &commands)
    }
  }

  mutating func disconnected(_ commands: inout [RequestCommand]) {
    connected = false
    readsNeedAuth = false
    holdsMessages = false
    probeID = nil
    for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence }) {
      switch subscription.phase {
      case .active, .awaitingAuth:
        if subscription.phase == .active, !subscription.eoseReceived {
          commands.append(.cancel(.eoseIdle(subscriptionID: subscription.id)))
        }
        if subscription.mode == .stream, subscription.operation == .req {
          if subscription.phase == .active { commands.append(.streamInterrupted(subscription.request, nil)) }
          // A live request is sent again on the next connection.
          subscriptions[subscription.id]?.phase = .queued(notBefore: nil)
          subscriptions[subscription.id]?.eoseReceived = false
          subscriptions[subscription.id]?.idleTimedOut = false
          subscriptions[subscription.id]?.authReplayed = false
        } else {
          end(subscription.id, .interrupted, &commands)
        }
      case .queued: break
      }
      // Refusals counted on the old connection say nothing about the next one.
      subscriptions[subscription.id]?.concurrencyRefusals = 0
      subscriptions[subscription.id]?.servedAt = nil
    }
    for publish in publishes.values where publish.phase != .queued(notBefore: nil) {
      let id = publish.event.id
      publishes[id]?.phase = .queued(notBefore: nil)
      publishes[id]?.authReplayed = false
      if publish.phase == .active { commands.append(.cancel(.publishAnswer)) }
      // Only the event sent on this connection; one that waited out a rate limit was not on its way.
      guard publish.phase == .active || publish.phase == .awaitingAuth else { continue }
      publishFailed(id, RelayReason("error: \(Self.cutOffWords)"), &commands)
    }
  }

  /// The event did not get through this time: it is tried again, or ends once it failed too often.
  mutating func publishFailed(_ id: EventID, _ reason: RelayReason, _ commands: inout [RequestCommand]) {
    publishes[id]?.failures += 1
    guard let publish = publishes[id], publish.failures >= config.publishAttempts else { return }
    endPublish(id, reason, &commands)
  }

  /// The event leaves the queue as not taken.
  mutating func endPublish(_ id: EventID, _ reason: RelayReason, _ commands: inout [RequestCommand]) {
    publishes[id] = nil
    commands.append(.published(id, accepted: false, reason: reason))
  }

  /// What the AUTH machine says of the messages held.
  mutating func auth(_ input: RequestInput, _ commands: inout [RequestCommand]) {
    switch input {
    case .replayAfterAuth: replayAfterAuth()
    case .failAwaitingAuth(let reason, let forNow): failAwaitingAuth(reason: reason, forNow: forNow, &commands)
    case .holdMessages(let holds): holdMessages(holds, &commands)
    default: break
    }
  }

  mutating func replayAfterAuth() {
    for (id, subscription) in subscriptions where subscription.phase == .awaitingAuth {
      subscriptions[id]?.phase = .queued(notBefore: nil)
      subscriptions[id]?.authReplayed = true
      subscriptions[id]?.isHeld = false
    }
    for (id, publish) in publishes where publish.phase == .awaitingAuth {
      publishes[id]?.phase = .queued(notBefore: nil)
      publishes[id]?.authReplayed = true
    }
  }

  /// An event ends as `auth-required:` when AUTH was refused, by whomever, and as `error:` when it only failed: the
  /// first is final for the one who sends it, the second is tried again.
  mutating func failAwaitingAuth(reason: String, forNow: Bool, _ commands: inout [RequestCommand]) {
    for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence })
    where subscription.phase == .awaitingAuth {
      if subscription.isHeld {
        askWithoutAuth(subscription.id)
      } else {
        end(subscription.id, .refused(reason), &commands)
      }
    }
    for publish in publishes.values.sorted(by: { $0.sequence < $1.sequence }) where publish.phase == .awaitingAuth {
      endPublish(publish.event.id, RelayReason("\(forNow ? "error" : "auth-required"): \(reason)"), &commands)
    }
  }
}
