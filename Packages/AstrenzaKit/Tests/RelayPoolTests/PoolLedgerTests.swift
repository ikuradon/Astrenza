import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import Testing

@testable import RelayPool

/// One ledger for every pool of the app (decision 0002, "Connecting anew has a floor").
@Suite(.hangCap)
struct PoolLedgerTests {
  typealias Fixtures = PoolFixtures
  let relay = Fixtures.relayA

  /// The path goes and comes back, each time long enough after the last, and the relay takes every connection that
  /// reaches it.
  private func breaks(_ bed: PoolTestBed, times: Int) async {
    for _ in 0..<times {
      await bed.pool.setNetworkPath(NetworkPathStatus(available: false))
      await bed.pool.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["cellular"]))
      await bed.pool.drain()
      await bed.relay(.opened)
      await bed.advance(by: PathNews.settling)
    }
  }

  /// Two accounts, and a pool made anew by a changed setting, share what the relay counts.
  @Test func twoAccountsShareOneLedger() async {
    let ledger = SharedConnectionLedger(clock: ManualMonotonicClock())
    let (first, second) = (PoolTestBed(ledger: ledger), PoolTestBed(ledger: ledger))
    // Their own clocks say something else than the ledger's.
    await second.advance(by: .hours(3))
    _ = await first.open(relay)
    _ = await second.open(relay)
    await breaks(first, times: 2)
    await breaks(second, times: 9)
    #expect(first.opens + second.opens == 5)
    let third = PoolTestBed(ledger: ledger)
    let key = await third.open(relay, opened: false)
    #expect(third.opens == 0)
    #expect(await third.pool.slots[key]?.session.connection.hold == ConnectionHold(until: .seconds(60), reason: .floor))
    // By its own clock it was held back at the second return, three seconds after the first.
    #expect(await second.pool.slots[key]?.session.connection.phase == .waiting(until: .seconds(3 * 3600 + 3 + 60)))
  }

  @Test func aPullPassesTheFloorOnce() async {
    let bed = PoolTestBed()
    _ = await bed.open(relay)
    await breaks(bed, times: 9)
    #expect(bed.opens == 5)
    await bed.pool.passFloor()
    await bed.pool.drain()
    #expect(bed.opens == 6)
    await bed.relay(.closed(code: nil))
    await bed.pool.passFloor()
    await bed.pool.drain()
    #expect(bed.opens == 6, "once a minute at most")
  }

  /// Whoever asks for something once goes elsewhere at once; what the account wrote stays for the relay.
  @Test func aQuestionDoesNotWaitForAFloor() async {
    let bed = PoolTestBed()
    let key = await bed.open(relay)
    await breaks(bed, times: 9)
    await bed.pool.submit(Fixtures.fetch("quote"), to: key)
    await bed.pool.publish(Fixtures.note1, to: key)
    await bed.pool.drain()
    #expect(await bed.finished("quote") == RequestOutcome(ends: [.interrupted]))
    await bed.advance(by: .minutes(1))
    await bed.relay(.opened)
    #expect(bed.sentTypes == ["EVENT"])
  }

  /// The relay says how long it wants to be left alone, and no pull skips that.
  @Test func aRelayThatRefusesIsLeftAlone() async {
    let meter = DataUseMeter()
    let bed = PoolTestBed(meter: meter)
    let key = await bed.open(relay, opened: false)
    await bed.relay(.closed(ConnectionEnd(status: 429, retryAfter: .minutes(5))))
    await bed.pool.passFloor()
    await breaks(bed, times: 3)
    await bed.advance(to: .seconds(299))
    #expect(bed.opens == 1)
    #expect(await bed.pool.slots[key]?.status?.hold == ConnectionHold(until: .seconds(300), reason: .refused))
    await bed.advance(by: .seconds(1))
    #expect(bed.opens == 2)
    #expect(meter.take().values.reduce(0) { $0 + $1.failures } == 1)
  }

  /// Somebody waits for a message: the relay's floor does not hold, and holds again for what else is asked there.
  @Test func messagesAreNeverHeldBack() async {
    let bed = PoolTestBed()
    let key = await bed.open(relay)
    await breaks(bed, times: 6)
    await bed.pool.submit(
      Fixtures.fetch("messages", Filter(kinds: [1059], tagValues: ["p": [Fixtures.account.publicKey.hex]])), to: key)
    await bed.pool.drain()
    #expect(bed.opens == 6)
    await breaks(bed, times: 1)
    #expect(bed.opens == 7, "the question is still open")
    await bed.pool.cancel(RequestID("messages"), on: key)
    await breaks(bed, times: 1)
    #expect(bed.opens == 7)
  }

  /// A signer's and a wallet's connections: counted for everybody, held back for nobody.
  @Test func aSignersConnectionsAreCountedAndNeverHeldBack() async {
    let ledger = SharedConnectionLedger(clock: ManualMonotonicClock())
    let signer = PoolTestBed(ledger: ledger, connectionRule: .counted)
    _ = await signer.open(relay)
    await breaks(signer, times: 9)
    #expect(signer.opens == 10)
    let account = PoolTestBed(ledger: ledger)
    _ = await account.open(relay, opened: false)
    #expect(account.opens == 0)
  }
}
