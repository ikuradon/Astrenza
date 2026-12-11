import AstrenzaCore
import Foundation
import RelayPool
import RelayPoolTestSupport
import Synchronization
import Testing

/// Owns a hosted driver like the pool does and records the wake-ups the driver let through.
actor DriverOwner {
  var driver: HostedTimerDriver<String>
  var accepted: [(String, Instant)] = []
  var dropped: [String] = []
  let clock: ManualMonotonicClock

  init(host: ManualTimerHost, clock: ManualMonotonicClock) {
    self.clock = clock
    let forwarder = WakeForwarder<String>()
    driver = HostedTimerDriver(host: host, clock: clock) { await forwarder.wake($0, $1) }
    forwarder.connect { [weak self] key, token in await self?.wake(key, token) }
  }

  func wake(_ key: String, _ token: TimerToken) {
    if driver.fire(key, token: token) {
      accepted.append((key, clock.now))
    } else {
      dropped.append(key)
    }
  }

  func schedule(_ key: String, at deadline: Instant) { driver.schedule(key, at: deadline) }
  func cancel(_ key: String) { driver.cancel(key) }
}

struct TimerDriverTests {
  /// Decision 0002, M2b-3 shell line: a fired timer that was moved or cancelled meanwhile is dropped (for example a
  /// stale AUTH timeout). The manual host fires cancelled wake-ups too, as a late real sleeper would.
  /// A forwarder that passed on many wake-ups is released like any other.
  @Test func aWakeForwarderUsedManyTimesIsReleased() async {
    let wakes = Mutex(0)
    var forwarder: WakeForwarder<Int>? = WakeForwarder()
    forwarder?.connect { _, _ in wakes.withLock { $0 += 1 } }
    for key in 0..<100_000 { await forwarder?.wake(key, TimerToken(0)) }
    forwarder = nil
    #expect(wakes.withLock { $0 } == 100_000)
  }

  @Test func movedAndCancelledWakeUpsAreDropped() async {
    let clock = ManualMonotonicClock()
    let host = ManualTimerHost(clock: clock)
    let owner = DriverOwner(host: host, clock: clock)
    await owner.schedule("auth", at: .seconds(30))
    await owner.schedule("ping", at: .seconds(120))
    await owner.schedule("auth", at: .seconds(45))  // Moved.
    await owner.cancel("ping")
    await owner.schedule("idle", at: .seconds(10))
    await host.advance(to: .seconds(200))
    let accepted = await owner.accepted
    #expect(accepted.map(\.0) == ["idle", "auth"])
    #expect(accepted.map(\.1) == [.seconds(10), .seconds(45)])
    #expect(await owner.dropped.sorted() == ["auth", "ping"])
    #expect(await owner.driver.pendingKeys.isEmpty)
  }

  @Test func aTimerScheduledAgainAfterItFiredFiresAgain() async {
    let clock = ManualMonotonicClock()
    let host = ManualTimerHost(clock: clock)
    let owner = DriverOwner(host: host, clock: clock)
    await owner.schedule("ping", at: .seconds(120))
    await host.advance(to: .seconds(120))
    await owner.schedule("ping", at: .seconds(240))
    await host.advance(to: .seconds(240))
    #expect(await owner.accepted.map(\.1) == [.seconds(120), .seconds(240)])
    #expect(await owner.dropped.isEmpty)
  }

  @Test func theTaskHostFiresADueTimer() async {
    let clock = SystemMonotonicClock()
    let host = TaskTimerHost(clock: clock)
    // A deadline already passed fires without sleeping; the test waits on the callback, not on wall time.
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      _ = host.arm(at: clock.now - .seconds(1)) { done.resume() }
    }
  }

  @Test func wallSecondsRoundDown() {
    struct Fixed: WallClock { let unixMilliseconds: Int64 }
    #expect(Fixed(unixMilliseconds: 1_700_000_000_999).unixSeconds == 1_700_000_000)
    #expect(Fixed(unixMilliseconds: -1).unixSeconds == -1)
  }

  @Test func theManualWallClockFollowsTheMonotonicClockAndCanJump() async {
    let clock = ManualMonotonicClock()
    let wall = ManualWallClock(following: clock, unixMillisecondsAtZero: 1_000)
    clock.move(to: .seconds(5))
    #expect(wall.unixMilliseconds == 6_000)
    wall.jump(by: .hours(1))
    #expect(wall.unixMilliseconds == 3_606_000)
    #expect(clock.now == .seconds(5))
  }
}

struct FakeTransportTests {
  @Test func actionsAreRecordedInOrderAndEventsReachTheReceiver() async throws {
    let transport = FakeTransport()
    let received = Received()
    let request = WebSocketRequest(
      url: try #require(URL(string: "wss://relay.example.com")), userAgent: "Astrenza/test", maximumMessageSize: 1)
    let connection = transport.connect(request) { await received.append($0) }
    connection.send("[\"CLOSE\",\"a\"]")
    connection.sendPing()
    connection.close(code: 1000)
    #expect(
      transport.actions.map(\.description) == [
        "#0 open wss://relay.example.com", "#0 > [\"CLOSE\",\"a\"]", "#0 ping", "#0 close 1000",
      ])
    await transport.latest?.deliver(.opened)
    await transport.latest?.deliver(text: "[\"NOTICE\",\"hi\"]")
    #expect(await received.events == [.opened, .message(Array("[\"NOTICE\",\"hi\"]".utf8))])
  }
}

actor Received {
  var events: [TransportEvent] = []
  func append(_ event: TransportEvent) { events.append(event) }
}
