import AstrenzaCore
import NostrKit
import RelayCore
import RelayPoolTestSupport
import StoreCore
import Testing

@testable import RelayPool

/// The pool shell on the fake transport: routing, wire order, verification and NIP-11. Every test drives time by hand
/// and drains explicitly; nothing waits on wall time.
@Suite(.timeLimit(.minutes(1)))
struct PoolTests {
  typealias Fixtures = PoolFixtures

  @Test func anOwnRelayConnectsAtOnceAndIdentifiesOnlyTheApp() async throws {
    let bed = PoolTestBed()
    _ = await bed.open(Fixtures.relayA, opened: false)
    let request = try #require(bed.transport.latest?.request)
    #expect(request.url.absoluteString == "wss://relay-a.example.com")
    #expect(request.userAgent == "Astrenza/0.1")
    #expect(!request.userAgent.contains(Fixtures.account.publicKey.hex))
    #expect(request.maximumMessageSize == 16 * 1024 * 1024)
    #expect(bed.fetcher.fetches == [Fixtures.relayA])
  }

  @Test func eventsAreReportedInWireOrderBeforeTheirEOSE() async {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    #expect(bed.reqIDs == ["rc-s1"])
    await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1)))
    await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note2)))
    await bed.relay(Fixtures.frame(.eose(subscriptionID: "rc-s1", hints: nil)))
    let trail = await bed.events.compactMap { event -> String? in
      switch event {
      case .events(_, _, let events): events.map { "event \($0.id.hex.prefix(6))" }.joined(separator: ",")
      case .caughtUp: "caught-up"
      default: nil
      }
    }
    #expect(trail.last == "caught-up")
    #expect(await bed.reportedEvents("home") == [Fixtures.note1.id, Fixtures.note2.id])
    let writes = await bed.store.writes
    #expect(writes.map(\.relay) == [Fixtures.relayA, Fixtures.relayA])
  }

  @Test func framesOfAReplacedSocketAreDropped() async throws {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    let first = try #require(bed.transport.latest)
    await bed.relay(.closed(code: 1006))
    await bed.advance(by: .seconds(2))
    #expect(bed.opens == 2, "reconnected after the backoff")
    // A late frame of the first socket must not reach the session.
    await first.deliver(text: Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1)))
    await bed.pool.drain()
    #expect(await bed.pool.staleFrames == 1)
    #expect(await bed.reportedEvents("home").isEmpty)
    await bed.relay(.opened)
    #expect(bed.reqIDs == ["rc-s1", "rc-s1"], "the stream is sent again on the new socket")
    await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1)))
    #expect(await bed.reportedEvents("home") == [Fixtures.note1.id])
  }

  @Test func anEventFromTwoRelaysIsVerifiedOnceAndStoredForBoth() async {
    let bed = PoolTestBed()
    let keyA = await bed.open(Fixtures.relayA)
    let keyB = await bed.open(Fixtures.relayB)
    await bed.pool.submit(Fixtures.fetch("a"), to: keyA)
    await bed.pool.submit(Fixtures.fetch("b"), to: keyB)
    await bed.pool.drain()
    let connections = bed.transport.connections
    await connections[0].deliver(text: Fixtures.frame(.event(subscriptionID: "rc-f1", event: Fixtures.note1)))
    await connections[1].deliver(text: Fixtures.frame(.event(subscriptionID: "rc-f1", event: Fixtures.note1)))
    await bed.pool.drain()
    #expect(await bed.pool.pipeline.verifications == 1)
    #expect(await bed.reportedEvents("a", key: keyA) == [Fixtures.note1.id])
    #expect(await bed.reportedEvents("b", key: keyB) == [Fixtures.note1.id])
    let writes = await bed.store.writes
    #expect(writes.map(\.relay) == [Fixtures.relayA, Fixtures.relayB])
  }

  /// The M2b-3 review's R1: relay A sends a note; relay B, asked for another author, sends that note's id and
  /// signature with fields that pass B's filter. B's request must not get the note, nor the store record it from B.
  @Test func aKnownIdWithOtherFieldsNeverReachesAnotherFilter() async {
    let bed = PoolTestBed()
    let keyA = await bed.open(Fixtures.relayA)
    let keyB = await bed.open(Fixtures.relayB)
    await bed.pool.submit(Fixtures.stream("a"), to: keyA)
    let other = Filter(authors: [Fixtures.account.publicKey], kinds: [1], limit: 10)
    await bed.pool.submit(Fixtures.stream("b", other), to: keyB)
    await bed.pool.drain()
    let connections = bed.transport.connections
    await connections[0].deliver(text: Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1)))
    await bed.pool.drain()
    let impostor = Fixtures.impostor(of: Fixtures.note1, author: Fixtures.account)
    #expect(other.matches(impostor), "the impostor passes B's filter")
    await connections[1].deliver(text: Fixtures.frame(.event(subscriptionID: "rc-s1", event: impostor)))
    await bed.pool.drain()
    #expect(await bed.reportedEvents("b", key: keyB).isEmpty)
    let rejected = await bed.events.filter { if case .rejected(keyB, _, _, _) = $0 { true } else { false } }
    #expect(rejected.count == 1)
    let writes = await bed.store.writes
    #expect(writes.map(\.relay) == [Fixtures.relayA])
  }

  @Test func aForgedCopyIsRejectedAndTheGenuineEventStillVerifies() async {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.forged(Fixtures.note1))))
    await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1)))
    let rejected = await bed.events.filter { if case .rejected = $0 { true } else { false } }
    #expect(rejected == [.rejected(key, RequestID("home"), Fixtures.note1.id, .invalidSignature)])
    #expect(await bed.reportedEvents("home") == [Fixtures.note1.id])
  }

  @Test func undecodableFramesAreNotedWithoutTheirContent() async {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.relay("[\"EVENT\"")
    let notes = await bed.events.compactMap { event -> ConnectionNote? in
      if case .connection(key, let note) = event { note } else { nil }
    }
    #expect(notes.contains { if case .undecodableFrame = $0 { true } else { false } })
  }

  @Test func theNIP11DocumentLimitsTheSession() async {
    let document = RelayInformationDocument(maxSubscriptions: 1)
    let bed = PoolTestBed(documents: [Fixtures.relayA: document])
    let key = await bed.open(Fixtures.relayA)
    #expect(await bed.events.contains(.information(Fixtures.relayA, document)))
    await bed.pool.submit(Fixtures.fetch("one"), to: key)
    await bed.pool.submit(Fixtures.fetch("two", Filter(kinds: [7])), to: key)
    await bed.pool.drain()
    #expect(bed.reqIDs == ["rc-f1"], "max_subscriptions 1 holds the second REQ")
    await bed.relay(Fixtures.frame(.eose(subscriptionID: "rc-f1", hints: nil)))
    #expect(bed.reqIDs == ["rc-f1", "rc-f2"])
  }

  @Test func aFailedNIP11FetchIsTriedAgainOnTheNextForeground() async {
    let bed = PoolTestBed()
    _ = await bed.open(Fixtures.relayA)
    #expect(await bed.events.contains(.information(Fixtures.relayA, nil)))
    bed.fetcher.set(RelayInformationDocument(maxLimit: 100), for: Fixtures.relayA)
    await bed.pool.setForeground(false)
    await bed.pool.setForeground(true)
    await bed.pool.drain()
    #expect(bed.fetcher.fetches == [Fixtures.relayA, Fixtures.relayA])
    #expect(await bed.events.contains(.information(Fixtures.relayA, RelayInformationDocument(maxLimit: 100))))
  }

  /// Decision 0002, M2b-3 shell line: a wake-up of a timer that was moved meanwhile is dropped. Each EVENT moves the
  /// stream's EOSE idle timeout (12 s); the manual host still fires every old wake-up, and none may time it out.
  @Test func movedTimersNeverReachTheSession() async {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    for second in stride(from: 10, through: 50, by: 10) {
      await bed.advance(to: .seconds(Int64(second)))
      let note = Fixtures.author.sign(createdAt: 1_700_000_000 + Int64(second), kind: 1, content: "tick \(second)")
      await bed.relay(Fixtures.frame(.event(subscriptionID: "rc-s1", event: note)))
    }
    await bed.advance(to: .seconds(61))
    #expect(await bed.pool.staleTimerWakeUps > 0)
    #expect(!(await bed.events.contains(.caughtUp(key, RequestID("home"), .timedOut))))
    await bed.advance(to: .seconds(63))
    #expect(await bed.events.contains(.caughtUp(key, RequestID("home"), .timedOut)))
  }

  @Test func aClosedSessionGetsNothingMore() async throws {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    let socket = try #require(bed.transport.latest)
    await bed.pool.closeSession(key)
    await bed.pool.drain()
    #expect(socket.closedByClient == 1000)
    #expect(await bed.events.contains(.sessionClosed(key)))
    await socket.deliver(text: Fixtures.frame(.event(subscriptionID: "rc-s1", event: Fixtures.note1)))
    await bed.advance(by: .minutes(10))
    #expect(await bed.reportedEvents("home").isEmpty)
    #expect(await bed.pool.timers.pendingKeys.isEmpty)
    #expect(await bed.pool.submit(Fixtures.fetch("late"), to: key) == false)
  }
}
