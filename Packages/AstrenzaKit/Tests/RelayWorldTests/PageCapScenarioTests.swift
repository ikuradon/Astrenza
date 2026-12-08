import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import Testing

/// A page cap proven by mistake must not stop later ranges on an honest relay (decision 0002, "Completeness").
struct PageCapScenarioTests {
  @Test(arguments: Pool.seeds)
  func aLateOlderEventDoesNotStopLaterCompletions(seed: UInt64) {
    var config = FakeRelayConfig(url: Pool.url(0))
    let sparse = PagingScenarioTests.sparse
    // The third REQ is the sparse range's confirmation below its oldest second; an older note reaches the relay just
    // before it, which looks like a boundary page cut at one event.
    let late = sparse.sign(createdAt: World.epoch + 50, kind: 1, content: "late sparse note")
    config.lateEvents = [3: [late]]
    let events = PagingScenarioTests.sparseNotes + PagingScenarioTests.busyNotes
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config, events: events)])
    world.broadcast(.foreground)
    world.startPager(
      relay: config.url, filter: Filter(authors: [sparse.publicKey], kinds: [1]), until: World.epoch + 200,
      pageLimit: 10)
    world.run(for: .minutes(5))
    #expect(world.pagers[0].provenCap == 1, "seed \(seed): the late event did not look like a cut page")
    #expect(world.pageCaps.cap(relay: config.url, now: world.clock.now) == nil, "seed \(seed): one proof seeded")
    // Another author's range on the same relay pages 10 of 10 and completes.
    let busy = Filter(authors: [PagingScenarioTests.busy.publicKey], kinds: [1])
    world.startPager(relay: config.url, filter: busy, until: World.epoch + 4000, pageLimit: 10)
    world.run(for: .minutes(5))
    #expect(world.pagers[1].largestPage == 10)
    #expect(world.pagers[1].status == .done, "seed \(seed): \(world.pagers[1].status)")
    #expect(world.records.completed.contains { $0.until == World.epoch + 4000 })
    // Even a cap proven twice by mistake is dropped by a larger page.
    world.startPager(relay: config.url, filter: busy, until: World.epoch + 3000, pageLimit: 10)
    world.run(for: .minutes(5))
    #expect(world.pagers[2].status == .done, "seed \(seed): \(world.pagers[2].status)")
  }
}
