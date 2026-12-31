import Foundation
import RelayPoolTestSupport
import Synchronization
import Testing

@testable import RelayPool

/// The lifecycle source on a private notification center (the M2b-3 review's R4): changes arrive in posting order,
/// including those posted right after the stream was made. There is no time in the background here, so the app is away as
/// soon as it was left.
@Suite(.hangCap)
struct LifecycleSourceTests {
  static let background = Notification.Name("synthetic.lifecycle.background")
  static let foreground = Notification.Name("synthetic.lifecycle.foreground")

  @MainActor
  @Test func changesArriveInPostingOrderFromTheFirstOne() async {
    let center = NotificationCenter()
    let source = LingeringLifecycle(
      center: center, background: Self.background, foreground: Self.foreground, isForeground: { true },
      time: { _ in nil })
    let subscription = source.subscribe()
    // Posted at once, before anything reads the stream: a background and its foreground must not swap.
    for _ in 0..<50 {
      center.post(name: Self.background, object: nil)
      center.post(name: Self.foreground, object: nil)
    }
    var received: [LifecycleChange] = []
    for await change in subscription.changes {
      received.append(change)
      if received.count == 100 { break }
    }
    let expected = (0..<100).map { LifecycleChange(number: $0 + 1, isForeground: $0 % 2 == 1) }
    #expect(received == expected)
  }

  /// The snapshot names the last change it reflects, read in the same main-actor turn as the state.
  @MainActor
  @Test func theSnapshotNamesTheChangesItReflects() async {
    let center = NotificationCenter()
    let state = Mutex(true)
    let source = LingeringLifecycle(
      center: center, background: Self.background, foreground: Self.foreground,
      isForeground: { state.withLock { $0 } }, time: { _ in nil })
    let subscription = source.subscribe()
    #expect(await subscription.snapshot() == LifecycleSnapshot(isForeground: true, after: 0))
    state.withLock { $0 = false }
    center.post(name: Self.background, object: nil)
    #expect(await subscription.snapshot() == LifecycleSnapshot(isForeground: false, after: 1))
  }

  /// The M2b-3 re-review's F3: `follow(lifecycle:)` has subscribed when it returns, and the pool starts in the app's
  /// state. A pool wired while the app is in the background connects nothing until the first foreground.
  @Test func followSubscribesBeforeItReturnsAndTakesTheCurrentState() async {
    let bed = PoolTestBed()
    let source = ScriptedLifecycleSource(snapshot: false)
    let following = await bed.pool.follow(lifecycle: source)
    #expect(source.subscriptions == 1, "subscribed before follow returned")
    #expect(await !bed.pool.foreground)
    _ = await bed.open(PoolFixtures.relayA, opened: false)
    #expect(bed.opens == 0, "no socket in the background")
    source.send(true)
    source.finish()
    await following.value
    await bed.pool.drain()
    #expect(await bed.pool.foreground)
    #expect(bed.opens == 1)
  }

  /// The M2b-3 gate's G5: a foreground then a background are buffered before the source returns a background
  /// snapshot, while an own-relay session already waits in the background. Both changes precede the snapshot and are
  /// dropped: no socket opens and the pool stays in the background.
  @Test func changesBufferedBeforeABackgroundSnapshotAreDropped() async {
    let bed = PoolTestBed()
    await bed.pool.setForeground(false)
    _ = await bed.open(PoolFixtures.relayA, opened: false)
    #expect(bed.opens == 0)
    let source = ScriptedLifecycleSource(snapshot: false, bufferedBeforeSnapshot: [true, false])
    let following = await bed.pool.follow(lifecycle: source)
    source.finish()
    await following.value
    await bed.pool.drain()
    #expect(bed.opens == 0, "no socket for a foreground that was already over")
    #expect(await !bed.pool.foreground)
  }

  /// The reverse: a background then a foreground buffered before a foreground snapshot, with an open own-relay
  /// socket. Both are dropped: the socket is not closed and reopened, and the pool stays in the foreground. A change
  /// after the snapshot still applies.
  @Test func changesBufferedBeforeAForegroundSnapshotAreDropped() async {
    let bed = PoolTestBed()
    _ = await bed.open(PoolFixtures.relayA)
    #expect(bed.opens == 1)
    let source = ScriptedLifecycleSource(snapshot: true, bufferedBeforeSnapshot: [false, true])
    let following = await bed.pool.follow(lifecycle: source)
    #expect(await bed.pool.foreground)
    source.send(false)
    source.finish()
    await following.value
    await bed.pool.drain()
    // Only the change after the snapshot ran: one close, and no reopen in between.
    #expect(bed.closes == [1000])
    #expect(bed.opens == 1)
    #expect(await !bed.pool.foreground)
  }
}

/// A lifecycle source the test drives: changes sent by hand, and a snapshot that can arrive after changes buffered
/// while it was read (posted after the subscription, before the state was read).
final class ScriptedLifecycleSource: ApplicationLifecycleSource {
  private struct State {
    var continuations: [AsyncStream<LifecycleChange>.Continuation] = []
    var subscriptions = 0
    var number = 0
  }

  private let state = Mutex(State())
  private let snapshotState: Bool
  private let bufferedBeforeSnapshot: [Bool]

  init(snapshot: Bool, bufferedBeforeSnapshot: [Bool] = []) {
    snapshotState = snapshot
    self.bufferedBeforeSnapshot = bufferedBeforeSnapshot
  }

  var subscriptions: Int { state.withLock { $0.subscriptions } }

  func subscribe() -> LifecycleSubscription {
    let (stream, continuation) = AsyncStream<LifecycleChange>.makeStream()
    state.withLock { state in
      state.continuations.append(continuation)
      state.subscriptions += 1
    }
    return LifecycleSubscription(changes: stream) { [self] in
      for value in bufferedBeforeSnapshot { send(value) }
      return LifecycleSnapshot(isForeground: snapshotState, after: state.withLock { $0.number })
    }
  }

  /// Lost when nothing has subscribed yet.
  func send(_ value: Bool) {
    state.withLock { state in
      state.number += 1
      for continuation in state.continuations {
        continuation.yield(LifecycleChange(number: state.number, isForeground: value))
      }
    }
  }

  func finish() {
    for continuation in state.withLock({ $0.continuations }) { continuation.finish() }
  }
}
