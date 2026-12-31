import Foundation
import Synchronization
import Testing

@testable import RelayPool

/// The connections stay for a moment after the app is left (docs/spec.md, "Relays and data").
@MainActor @Suite(.hangCap)
struct LingeringLifecycleTests {
  /// The app, the time the system gives it and the clock, moved by hand.
  @MainActor
  final class App {
    let center = NotificationCenter()
    var isForeground = true
    var givesTime = true
    /// The system wants its time back.
    private(set) var expire: (@MainActor @Sendable () -> Void)?
    private(set) var timesEnded = 0
    private let clocks = Mutex<[Duration: AsyncStream<Void>.Continuation]>([:])

    private(set) lazy var lifecycle = LingeringLifecycle(
      center: center, background: LifecycleSourceTests.background, foreground: LifecycleSourceTests.foreground,
      isForeground: { [unowned self] in isForeground },
      time: { [unowned self] expired in
        guard givesTime else { return nil }
        expire = expired
        return { [unowned self] in timesEnded += 1 }
      },
      wait: { [unowned self] duration in
        let (stream, clock) = AsyncStream<Void>.makeStream()
        clocks.withLock { $0[duration] = clock }
        for await _ in stream { return }
        throw CancellationError()
      })

    func leave() {
      isForeground = false
      center.post(name: LifecycleSourceTests.background, object: nil)
    }

    func comeBack() {
      center.post(name: LifecycleSourceTests.foreground, object: nil)
      isForeground = true
    }

    /// Lets this much time pass for who waits for it.
    func pass(_ duration: Duration) async {
      while true {
        if let clock = clocks.withLock({ $0.removeValue(forKey: duration) }) {
          _ = clock.yield()
          return
        }
        await Task.yield()
      }
    }
  }

  @Test func theConnectionsStayForAMomentAndTheTimeEndsOnceTheyAreClosed() async {
    let app = App()
    let subscription = app.lifecycle.subscribe()
    var changes = subscription.changes.makeAsyncIterator()
    #expect(await subscription.snapshot() == LifecycleSnapshot(place: .front, after: 0))
    app.leave()
    #expect(await changes.next() == LifecycleChange(number: 1, place: .leaving))
    #expect(await app.lifecycle.subscribe().snapshot() == LifecycleSnapshot(place: .leaving, after: 1))
    await app.pass(LingeringLifecycle.stay)
    #expect(await changes.next() == LifecycleChange(number: 2, place: .away))
    #expect(app.timesEnded == 0, "the app would be suspended with its connections open")
    await app.pass(LingeringLifecycle.closing)
    while app.timesEnded == 0 { await Task.yield() }
    #expect(await subscription.snapshot() == LifecycleSnapshot(place: .away, after: 2))
  }

  @Test func whoComesBackInTimeFindsThemOpen() async {
    let app = App()
    var changes = app.lifecycle.subscribe().changes.makeAsyncIterator()
    for round in 0..<2 {
      app.leave()
      app.comeBack()
      #expect(app.timesEnded == round + 1)
    }
    app.leave()
    for number in 1...5 {
      #expect(
        await changes.next() == LifecycleChange(number: number, place: number.isMultiple(of: 2) ? .front : .leaving))
    }
  }

  /// The system wants its time back early, or gives none at all.
  @Test(arguments: [true, false])
  func theyCloseAtTheSystemsWord(givesTime: Bool) async {
    let app = App()
    app.givesTime = givesTime
    let subscription = app.lifecycle.subscribe()
    var changes = subscription.changes.makeAsyncIterator()
    app.leave()
    if givesTime {
      #expect(await changes.next()?.place == .leaving)
      app.expire?()
    }
    #expect(await changes.next()?.place == .away)
    await app.lifecycle.hasLeft()
  }
}
