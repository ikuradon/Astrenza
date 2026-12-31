import AstrenzaCore
import NostrKit
import RelayCore
import RelayPoolTestSupport
import Testing

@testable import RelayPool

/// "Most relays are failing" on the screen: when it comes, and that it goes again.
@Suite(.hangCap)
struct PoolOutageLineTests {
  static let relays = (0..<20).map { RelayURL("wss://" + "relay\($0).example.com") }

  /// The pool, and how many of its connections the relays have answered.
  private struct Relays {
    let bed = PoolTestBed()
    var answered = 0

    var lines: [Bool] {
      get async { await bed.events.compactMap { if case .outage(let isOn) = $0 { isOn } else { nil } } }
    }

    /// Lets `time` pass: a relay that is tried opens, unless it is among `dead`. None of them ever says a word, so the
    /// time ends before the first ping would find that out.
    mutating func pass(_ time: Interval, dead: Set<RelayURL> = []) async {
      let end = bed.clock.now + time
      while bed.clock.now < end {
        await bed.advance(by: .milliseconds(500))
        let connections = bed.transport.connections
        for connection in connections[answered...] {
          let isDead = dead.contains(RelayURL(connection.request.url.absoluteString))
          await connection.deliver(isDead ? .closed(code: 1006) : .opened)
        }
        answered = connections.count
        await bed.pool.drain()
      }
    }
  }

  /// Twenty open relays whose sockets have all just been closed.
  private static func allDropped() async -> Relays {
    var play = Relays()
    for relay in relays { _ = await play.bed.open(relay) }
    play.answered = play.bed.transport.connections.count
    for connection in play.bed.transport.connections { await connection.deliver(.closed(code: 1006)) }
    await play.bed.pool.drain()
    return play
  }

  @Test func itComesOnceAndGoesThoughThreeRelaysStayDead() async {
    var play = await Self.allDropped()
    await play.pass(.seconds(20), dead: Set(Self.relays))
    #expect(await play.lines == [true])
    await play.pass(.seconds(90), dead: Set(Self.relays[..<3]))
    #expect(await play.lines == [true, false])
  }

  @Test func aChangeOfNetworkShowsNone() async {
    var play = await Self.allDropped()
    await play.pass(.seconds(3), dead: Set(Self.relays))
    await play.pass(.seconds(90))
    #expect(await play.lines.isEmpty)
  }

  /// The app closes its connections itself when it is left. What failed before says nothing on the return.
  @Test func leavingTheAppAndComingBackShowsNone() async {
    var play = await Self.allDropped()
    await play.pass(.seconds(3))
    await play.bed.pool.setForeground(false)
    await play.bed.advance(by: .minutes(5))
    await play.bed.pool.setForeground(true)
    await play.pass(.seconds(90))
    #expect(await play.lines.isEmpty)
  }
}
