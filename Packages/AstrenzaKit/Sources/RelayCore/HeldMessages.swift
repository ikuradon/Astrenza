import NostrKit

// Reads of direct messages on a relay the account takes them on (NIP-17). Some of those relays leave the messages out for
// a reader who did not authenticate, and say nothing of it: the answer looks like that of a relay that has none. A
// challenge says that the relay may be one of them. So from the challenge on such a read is treated as if the relay had
// refused it with `auth-required`: it is held, AUTH runs, and it is sent once the relay knows who reads.
extension RequestMachine {
  /// The old kind (NIP-04) and the wraps (NIP-59).
  static let messageKinds: Set<Int> = [4, 1_059]

  /// How a read ends whose answer proves nothing: what came is kept, and nobody takes it for all there is.
  static let unproven = ChunkEnd.refused("the relay may hold messages back: it does not know who reads")

  /// Messages are never read by a stream.
  private func readsMessages(_ subscription: Subscription) -> Bool {
    subscription.mode == .fetch && subscription.operation == .req && !subscription.isUnproven
      && subscription.filters.contains { !Self.messageKinds.isDisjoint(with: $0.kinds ?? []) }
  }

  /// What was asked before the challenge came is asked again, under a new id: an answer to the old one that is still on
  /// its way counts for nothing.
  mutating func holdMessages(_ holds: Bool, _ commands: inout [RequestCommand]) {
    holdsMessages = holds
    guard holds else { return }
    for asked in subscriptions.values.sorted(by: { $0.sequence < $1.sequence })
    where asked.phase == .active && readsMessages(asked) {
      closeIfActive(asked.id, &commands)
      subscriptions[asked.id] = nil
      subscriptionNumber += 1
      let id = "\(config.subscriptionPrefix)f\(subscriptionNumber)"
      subscriptions[id] = Subscription(
        id: id, request: asked.request, mode: asked.mode, operation: asked.operation, filters: asked.filters,
        sequence: asked.sequence, phase: .queued(notBefore: nil))
      if let index = requests[asked.request]?.chunks.firstIndex(of: asked.id) {
        requests[asked.request]?.chunks[index] = id
      }
    }
  }

  /// Every read of messages that would go out now waits for AUTH, which the first one starts.
  mutating func holdQueuedMessages(_ commands: inout [RequestCommand]) {
    var holdsAny = false
    for (id, subscription) in subscriptions where readsMessages(subscription) {
      guard case .queued = subscription.phase else { continue }
      subscriptions[id]?.phase = .awaitingAuth
      subscriptions[id]?.isHeld = true
      holdsAny = true
    }
    if holdsAny { commands.append(.authRequired) }
  }

  /// AUTH failed, but the relay refused no read: it is asked all the same, and its answer proves nothing.
  mutating func askWithoutAuth(_ id: String) {
    subscriptions[id]?.phase = .queued(notBefore: nil)
    subscriptions[id]?.isHeld = false
    subscriptions[id]?.isUnproven = true
  }
}
