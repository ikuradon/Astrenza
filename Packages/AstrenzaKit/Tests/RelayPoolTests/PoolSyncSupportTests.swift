import AstrenzaCore
import NostrKit
import RelayCore
import RelayPoolTestSupport
import StoreCore
import Testing

@testable import RelayPool

/// What the sync shell needs from the pool (decision 0002, M2b-5 shell lines): session status reports, store failures
/// that name the events, and the socket cap together with the relay budget.
@Suite(.hangCap)
struct PoolSyncSupportTests {
  typealias Fixtures = PoolFixtures

  static func statuses(_ bed: PoolTestBed, _ key: SessionKey) async -> [SessionStatus] {
    await bed.events.compactMap { if case .status(key, let status) = $0 { status } else { nil } }
  }

  @Test func aSessionReportsItsStatusWhenItChanges() async throws {
    let bed = PoolTestBed(documents: [Fixtures.relayA: RelayInformationDocument(maxSubscriptions: 3)])
    let key = await bed.open(Fixtures.relayA, role: .outbox, opened: false)
    var statuses = await Self.statuses(bed, key)
    #expect(statuses.last?.phase == .idle)
    #expect(statuses.last?.limits.maxSubscriptions == 3, "the NIP-11 limits are part of it")
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    #expect(await Self.statuses(bed, key).last?.phase == .connecting)
    await bed.relay(.opened)
    statuses = await Self.statuses(bed, key)
    #expect(statuses.last?.phase == .open(since: .zero))
    #expect(zip(statuses, statuses.dropFirst()).allSatisfy { $0 != $1 }, "a status is reported only when it changed")
    await bed.relay(.closed(code: nil))
    guard case .waiting = await Self.statuses(bed, key).last?.phase else {
      Issue.record("expected waiting after the drop")
      return
    }
  }

  /// A status is reported after the output of the input that changed it: the events and end of a request come
  /// first.
  @Test func aStatusFollowsTheOutputOfItsInput() async throws {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.fetch("page"), to: key)
    await bed.pool.drain()
    await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-f1", event: Fixtures.note1)))
    await bed.relay(.closed(code: nil))
    let trail = await bed.events.compactMap { event -> String? in
      switch event {
      case .events: "events"
      case .finished: "finished"
      case .status(_, let status): if case .waiting = status.phase { "waiting" } else { nil }
      default: nil
      }
    }
    #expect(trail == ["events", "finished", "waiting"])
  }

  @Test func aStoreFailureNamesTheEventsOfTheBatchBeforeTheyAreReported() async throws {
    let bed = PoolTestBed(eventStore: FailingPoolStore())
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1)))
    let events = await bed.events
    let failure = try #require(events.firstIndex { if case .storeFailed = $0 { true } else { false } })
    let report = try #require(events.firstIndex { if case .events = $0 { true } else { false } })
    #expect(failure < report)
    guard case .storeFailed(let relay, let ids, _) = events[failure] else { return }
    #expect(relay == Fixtures.relayA && ids == [Fixtures.note1.id])
  }

  @Test func theSocketCapRefusesSessionsPastIt() async {
    var configuration = RelayPoolConfiguration(seed: 1)
    configuration.sessionLimits = SessionLimits(socketCap: 2)
    let bed = PoolTestBed(configuration: configuration)
    let keyA = await bed.open(Fixtures.relayA, role: .discovery, opened: false)
    let keyB = await bed.open(Fixtures.relayB, role: .outbox, opened: false)
    let keyC = await bed.open(Fixtures.relayC, role: .own, opened: false)
    #expect(await bed.pool.sessionKeys == [keyA, keyB])
    #expect(await !bed.pool.hasSession(keyC))
    #expect(await bed.events.contains(.dropped(.sessionLimitReached(keyC))))
    #expect(await bed.pool.submit(Fixtures.fetch("refused"), to: keyC) == false)
    #expect(bed.opens == 0)
    await bed.pool.closeSession(keyA)
    _ = await bed.open(Fixtures.relayC, role: .own, opened: false)
    #expect(await bed.pool.hasSession(keyC), "a closed session frees its place")
  }

  /// The relay budget counts own and outbox sessions; discovery sessions count only toward the socket cap.
  @Test func theRelayBudgetCountsOwnAndOutboxSessions() async {
    var configuration = RelayPoolConfiguration(seed: 1)
    configuration.sessionLimits = SessionLimits(socketCap: 3, relayBudget: 1)
    let bed = PoolTestBed(configuration: configuration)
    let own = await bed.open(Fixtures.relayA, role: .own, opened: false)
    let outbox = await bed.open(Fixtures.relayB, role: .outbox, opened: false)
    let discovery = await bed.open(Fixtures.relayC, role: .discovery, opened: false)
    #expect(await bed.pool.sessionKeys == [own, discovery])
    #expect(await bed.events.contains(.dropped(.sessionLimitReached(outbox))))
    await bed.pool.setSessionLimits(SessionLimits(socketCap: 3, relayBudget: 2))
    _ = await bed.open(Fixtures.relayB, role: .outbox, opened: false)
    #expect(await bed.pool.hasSession(outbox), "a raised budget lets the next open through")
  }
}

/// A store that fails every write.
actor FailingPoolStore: PoolEventStore {
  struct Failure: Error {}

  func store(_ events: [VerifiedEvent], from relay: RelayURL, for requests: [RequestID]) throws -> Int {
    throw Failure()
  }
}
