import Synchronization

/// Forwards the pool's output to a shell, which is created after the pool it owns.
package final class PoolOutputForwarder: RelayPoolOutput {
  /// The closure sits in a struct, not bare in the mutex: a function value read through the mutex's `inout` comes back
  /// wrapped in more reabstraction thunks on every read, so each batch would lengthen the chain until releasing the
  /// forwarder overflowed the stack.
  private struct Target {
    let receive: @Sendable ([PoolEvent]) async -> Void
  }

  private let target = Mutex<Target?>(nil)

  package init() {}

  package func connect(_ receive: @escaping @Sendable ([PoolEvent]) async -> Void) {
    target.withLock { $0 = Target(receive: receive) }
  }

  package func receive(_ events: [PoolEvent]) async {
    let target = target.withLock { $0 }
    await target?.receive(events)
  }
}
