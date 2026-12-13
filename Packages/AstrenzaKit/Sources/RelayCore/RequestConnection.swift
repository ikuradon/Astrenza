import AstrenzaCore
import NostrKit

// The connection going away, and the messages held for AUTH.
extension RequestMachine {
  mutating func connection(_ input: RequestInput, _ commands: inout [RequestCommand]) {
    switch input {
    case .connected: connected = true
    case .disconnected: disconnected(&commands)
    case .connectAttemptFailed:
      // Fetches waiting for this attempt cannot be sent now; their callers decide whether to ask again. Streams wait.
      for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence })
      where subscription.mode == .fetch {
        end(subscription.id, .interrupted, &commands)
      }
    default:
      closedForGood = true
      if connected { disconnected(&commands) }
      for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence }) {
        end(subscription.id, .interrupted, &commands)
      }
      for publish in publishes.values.sorted(by: { $0.sequence < $1.sequence }) {
        commands.append(
          .published(publish.event.id, accepted: false, reason: RelayReason("error: relay closed for good")))
      }
      publishes = [:]
    }
  }

  mutating func disconnected(_ commands: inout [RequestCommand]) {
    connected = false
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
    for (id, publish) in publishes where publish.phase != .queued(notBefore: nil) {
      publishes[id]?.phase = .queued(notBefore: nil)
      publishes[id]?.authReplayed = false
    }
  }

  mutating func replayAfterAuth() {
    for (id, subscription) in subscriptions where subscription.phase == .awaitingAuth {
      subscriptions[id]?.phase = .queued(notBefore: nil)
      subscriptions[id]?.authReplayed = true
    }
    for (id, publish) in publishes where publish.phase == .awaitingAuth {
      publishes[id]?.phase = .queued(notBefore: nil)
      publishes[id]?.authReplayed = true
    }
  }

  mutating func failAwaitingAuth(reason: String, _ commands: inout [RequestCommand]) {
    for subscription in subscriptions.values.sorted(by: { $0.sequence < $1.sequence })
    where subscription.phase == .awaitingAuth {
      end(subscription.id, .refused(reason), &commands)
    }
    for publish in publishes.values.sorted(by: { $0.sequence < $1.sequence }) where publish.phase == .awaitingAuth {
      publishes[publish.event.id] = nil
      commands.append(.published(publish.event.id, accepted: false, reason: RelayReason("auth-required: \(reason)")))
    }
  }
}
