import RelayPool
import Synchronization
import Testing

@testable import Sync

struct PoolOutputForwarderTests {
  /// A forwarder that passed on many batches of the pool's output is released like any other (the old sync is
  /// released when a settings change replaces it).
  @Test func aForwarderUsedManyTimesIsReleased() async {
    let batches = Mutex(0)
    var forwarder: PoolOutputForwarder? = PoolOutputForwarder()
    forwarder?.connect { _ in batches.withLock { $0 += 1 } }
    for _ in 0..<100_000 { await forwarder?.receive([]) }
    forwarder = nil
    #expect(batches.withLock { $0 } == 100_000)
  }
}
