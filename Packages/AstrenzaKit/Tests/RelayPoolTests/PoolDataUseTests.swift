import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import Testing

@testable import RelayPool

/// What the pool counts of its relays (docs/spec.md, "Data use").
@Suite(.hangCap)
struct PoolDataUseTests {
  typealias Fixtures = PoolFixtures

  @Test func aRelayIsCountedByWhatItSentAndHowMuchOfItWasNew() async throws {
    let meter = DataUseMeter()
    let bed = PoolTestBed(meter: meter)
    let first = await bed.open(Fixtures.relayA)
    let second = await bed.open(Fixtures.relayB)
    await bed.pool.submit(Fixtures.stream("one"), to: first)
    await bed.pool.submit(Fixtures.stream("two"), to: second)
    await bed.pool.drain()
    let sockets = bed.transport.connections
    let old = Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1))
    let new = Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note2))
    await sockets[0].deliver(text: old)
    await bed.pool.drain()
    // The same post from another relay, on mobile data by now, and one more.
    meter.setNetwork(.mobile)
    await sockets[1].deliver(text: old)
    await sockets[1].deliver(text: new)
    await sockets[1].deliver(.closed(code: 1006))
    await bed.pool.drain()

    let counts = meter.take()
    let wifi = try #require(counts[DataUseKey(.relay(Fixtures.relayA), .wifi)])
    #expect(wifi.down == Int64(old.utf8.count))
    #expect(wifi.up == bed.transport.sentTexts.first.map { Int64($0.utf8.count) })
    #expect([wifi.events, wifi.newEvents, wifi.connections, wifi.failures] == [1, 1, 1, 0])
    #expect(wifi.purposes == .own)
    #expect(counts[DataUseKey(.relay(Fixtures.relayA), .mobile)] == nil)
    let mobile = try #require(counts[DataUseKey(.relay(Fixtures.relayB), .mobile)])
    #expect(mobile.down == Int64(old.utf8.count + new.utf8.count))
    #expect([mobile.events, mobile.newEvents, mobile.connections, mobile.failures] == [2, 1, 0, 1])
    #expect(meter.take().isEmpty)
  }

  /// By what it was asked and sent, not by the role its connection was opened with.
  @Test func aRelayIsForWhatItWasAsked() async {
    let meter = DataUseMeter()
    let bed = PoolTestBed(meter: meter)
    let other = await bed.open(Fixtures.relayC, role: .discovery)
    func purposes(_ asked: Filter...) async -> RelayPurposes? {
      _ = meter.take()
      for (index, filter) in asked.enumerated() {
        await bed.pool.submit(Fixtures.fetch("\(index)-\(filter)", filter), to: other)
      }
      return meter.take().first?.value.purposes
    }
    let author = Fixtures.author.publicKey
    #expect(await purposes(Filter(authors: [author], kinds: [0, 3, 10_002])) == .lookups)
    #expect(await purposes(Fixtures.notes) == .people)
    #expect(await purposes(Filter(kinds: [1], search: "synthetic")) == .search)
    #expect(
      await purposes(Filter(kinds: [1059], tagValues: ["p": [author.hex]]), Fixtures.notes) == [.messages, .people])
    await bed.pool.setOwnRelays([Fixtures.relayC], for: Fixtures.account.publicKey)
    #expect(await purposes(Fixtures.notes) == .own)
  }
}
