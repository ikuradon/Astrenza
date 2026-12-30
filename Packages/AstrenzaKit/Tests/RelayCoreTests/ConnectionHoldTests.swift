import AstrenzaCore
import Testing

@testable import RelayCore

/// When nobody connects, whatever happens to the path, the app or the pool (decision 0002, "Connecting anew has a
/// floor").
struct ConnectionHoldTests {
  /// Everything that skips a backoff.
  private func pokes(_ harness: inout ConnectionHarness) -> [ConnectionCommand] {
    var commands: [ConnectionCommand] = []
    for input in [
      ConnectionInput.networkPath(available: false), .networkPath(available: true), .networkPath(available: true),
      .background, .foreground, .resetBackoff, .demand(true), .letThrough,
    ] { commands += harness.send(input) }
    return commands
  }

  @Test func aRefusalOutlastsAChangeOfPath() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    let refused = harness.send(.closed(ConnectionEnd(status: 429), refusedUntil: .seconds(300)))
    #expect(refused.contains(.attemptFailed), "what asks for it goes elsewhere")
    #expect(harness.machine.failures == 0, "the relay is there: it is not failing")
    harness.advance(by: .seconds(10))
    #expect(!pokes(&harness).contains(.open))
    #expect(harness.machine.hold == ConnectionHold(until: .seconds(300), reason: .refused))
    #expect(!harness.advance(to: Instant(milliseconds: 299_999)).contains(.open))
    #expect(harness.advance(by: .milliseconds(1)).contains(.open))
    #expect(harness.machine.hold == nil)
  }

  /// Also when it said so on an open connection, and to a relay nobody asks anything at the moment.
  @Test func aLazyRelayThatRefusedIsLeftAloneToo() {
    var harness = ConnectionHarness(policy: .lazy)
    harness.send(.demand(true))
    harness.send(.opened)
    #expect(harness.send(.closed(ConnectionEnd(code: 1008), refusedUntil: .seconds(30))).contains(.down))
    harness.send(.demand(false))
    harness.send(.networkPath(available: false))
    harness.advance(by: .seconds(5))
    harness.send(.networkPath(available: true))
    #expect(!harness.send(.demand(true)).contains(.open))
    #expect(harness.advance(to: .seconds(30)).contains(.open))
  }

  /// HTTP 503: the ordinary backoff, and nothing skips it.
  @Test func aBusyRelayGetsItsWholeBackoff() throws {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    harness.send(.closed(ConnectionEnd(status: 503)))
    #expect(harness.machine.failures == 1)
    let delay = try #require(harness.reconnectDelay)
    #expect(ConnectionTests.within(delay, 1))
    #expect(!pokes(&harness).contains(.open))
    #expect(harness.advance(by: delay).contains(.open))
  }

  /// The ledger did not let the attempt through: nothing failed, and the next one comes when it said.
  @Test func anAttemptThatIsHeldBackIsNoFailure() {
    var harness = ConnectionHarness(policy: .keep)
    harness.send(.foreground)
    let held = harness.send(.heldBack(ConnectionHold(until: .seconds(40), reason: .floor)))
    #expect(!held.contains(.attemptFailed))
    #expect(harness.machine.failures == 0)
    harness.send(.networkPath(available: false))
    #expect(!harness.send(.networkPath(available: true)).contains(.open))
    #expect(harness.send(.letThrough).contains(.open), "a pull passes")
    harness.send(.heldBack(ConnectionHold(until: .seconds(40), reason: .floor)))
    #expect(harness.advance(to: .seconds(40)).contains(.open))
  }
}
