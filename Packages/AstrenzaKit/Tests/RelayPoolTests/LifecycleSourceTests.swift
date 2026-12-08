import Foundation
import RelayPoolTestSupport
import Synchronization
import Testing

@testable import RelayPool

/// The lifecycle source on a private notification center (the M2b-3 review's R4): changes arrive in posting order,
/// including those posted right after the stream was made.
@Suite(.timeLimit(.minutes(1)))
struct LifecycleSourceTests {
  static let background = Notification.Name("synthetic.lifecycle.background")
  static let foreground = Notification.Name("synthetic.lifecycle.foreground")

  @MainActor
  @Test func changesArriveInPostingOrderFromTheFirstOne() async {
    let center = NotificationCenter()
    let source = NotificationLifecycleSource(
      center: center, background: Self.background, foreground: Self.foreground, isForeground: { true })
    let stream = source.foregroundChanges()
    // Posted at once, before anything reads the stream: a background and its foreground must not swap.
    for _ in 0..<50 {
      center.post(name: Self.background, object: nil)
      center.post(name: Self.foreground, object: nil)
    }
    var received: [Bool] = []
    for await value in stream {
      received.append(value)
      if received.count == 100 { break }
    }
    let expected = (0..<50).flatMap { _ in [false, true] }
    #expect(received == expected)
  }

  /// The M2b-3 re-review's F3: `follow(lifecycle:)` has subscribed when it returns, and the pool starts in the app's
  /// state. A pool wired while the app is in the background connects nothing until the first foreground.
  @Test func followSubscribesBeforeItReturnsAndTakesTheCurrentState() async {
    let bed = PoolTestBed()
    let source = ScriptedLifecycleSource(isForeground: false)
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
}

/// A lifecycle source the test drives: a fixed current state and changes sent by hand.
final class ScriptedLifecycleSource: ApplicationLifecycleSource {
  private let state = Mutex<(continuations: [AsyncStream<Bool>.Continuation], subscriptions: Int)>(([], 0))
  private let current: Bool

  init(isForeground: Bool) {
    current = isForeground
  }

  var subscriptions: Int { state.withLock { $0.subscriptions } }

  func foregroundChanges() -> AsyncStream<Bool> {
    let (stream, continuation) = AsyncStream<Bool>.makeStream()
    state.withLock { state in
      state.continuations.append(continuation)
      state.subscriptions += 1
    }
    return stream
  }

  func isForeground() async -> Bool { current }

  /// Lost when nothing has subscribed yet.
  func send(_ value: Bool) {
    for continuation in state.withLock({ $0.continuations }) { continuation.yield(value) }
  }

  func finish() {
    for continuation in state.withLock({ $0.continuations }) { continuation.finish() }
  }
}
