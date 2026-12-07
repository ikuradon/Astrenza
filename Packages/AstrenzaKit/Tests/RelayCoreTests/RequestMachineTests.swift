import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

struct RequestHarness {
  var machine: RequestMachine
  var clock = ManualClock<RequestTimer>()
  var commands: [RequestCommand] = []

  init(information: RelayInformation = RelayInformation(), connected: Bool = true) {
    machine = RequestMachine()
    send(.information(information))
    if connected { send(.connected) }
  }

  @discardableResult
  mutating func send(_ input: RequestInput) -> [RequestCommand] {
    let output = machine.handle(input, now: clock.now)
    for command in output {
      switch command {
      case .schedule(let timer, let at): clock.schedule(timer, at: at)
      case .cancel(let timer): clock.cancel(timer)
      default: break
      }
    }
    commands += output
    return output
  }

  @discardableResult
  mutating func advance(to instant: Instant) -> [RequestCommand] {
    var output: [RequestCommand] = []
    while let timer = clock.popNext(notAfter: instant) { output += send(.timer(timer)) }
    _ = clock.advance(to: instant)
    return output
  }

  @discardableResult
  mutating func receive(_ message: RelayMessage) -> [RequestCommand] { send(.received(message)) }

  static func sent(_ commands: [RequestCommand]) -> [ClientMessage] {
    commands.compactMap { if case .send(let message) = $0 { message } else { nil } }
  }

  static func reqIDs(_ commands: [RequestCommand]) -> [String] {
    sent(commands).compactMap { if case .req(let id, _) = $0 { id } else { nil } }
  }

  static func finished(_ commands: [RequestCommand]) -> [RequestID: RequestOutcome] {
    var result: [RequestID: RequestOutcome] = [:]
    for case .finished(let id, let outcome) in commands { result[id] = outcome }
    return result
  }
}

struct RequestMachineTests {
  static let author = TestSigner(label: "relaycore-requests")
  static let note = author.sign(createdAt: 1_700_000_100, kind: 1, content: "synthetic note")
  static let older = author.sign(createdAt: 1_700_000_050, kind: 1, content: "older synthetic note")
  static let notes = Filter(authors: [author.publicKey], kinds: [1])

  static func fetch(_ name: String, _ filters: [Filter] = [notes]) -> RequestInput {
    .submit(RequestSpec(id: RequestID(name), mode: .fetch, filters: filters))
  }

  static func stream(_ name: String, _ filters: [Filter] = [notes]) -> RequestInput {
    .submit(RequestSpec(id: RequestID(name), mode: .stream, filters: filters))
  }

  @Test func queueRespectsMaxSubscriptionsAndReleasesASlotOnlyWithClose() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 2))
    harness.send(Self.fetch("a"))
    harness.send(Self.fetch("b"))
    let third = harness.send(Self.fetch("c"))
    #expect(RequestHarness.reqIDs(harness.commands) == ["rc-f1", "rc-f2"])
    #expect(RequestHarness.sent(third).isEmpty)
    #expect(harness.machine.activeCount == 2)
    let afterEOSE = harness.receive(.eose(subscriptionID: "rc-f1", hints: nil))
    #expect(
      RequestHarness.sent(afterEOSE) == [
        .close(subscriptionID: "rc-f1"), .req(subscriptionID: "rc-f3", filters: [Self.notes]),
      ])
    #expect(harness.machine.peakActive == 2)
  }

  @Test func liveAndOneShotNeverShareAREQ() {
    var harness = RequestHarness()
    harness.send(Self.stream("live"))
    harness.send(Self.fetch("page"))
    #expect(RequestHarness.reqIDs(harness.commands) == ["rc-s1", "rc-f2"])
    harness.receive(.event(subscriptionID: "rc-s1", event: Self.note))
    harness.receive(.event(subscriptionID: "rc-f2", event: Self.older))
    let events = harness.commands.compactMap { if case .event(let id, let event) = $0 { (id, event.id) } else { nil } }
    #expect(events.map(\.0) == [RequestID("live"), RequestID("page")])
    // The stream stays open after EOSE; the fetch is closed.
    let streamEOSE = harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    #expect(streamEOSE.contains(.caughtUp(RequestID("live"), .eose(hints: nil))))
    #expect(RequestHarness.sent(streamEOSE).isEmpty)
    let fetchEOSE = harness.receive(.eose(subscriptionID: "rc-f2", hints: [.finish]))
    #expect(RequestHarness.sent(fetchEOSE) == [.close(subscriptionID: "rc-f2")])
    #expect(RequestHarness.finished(fetchEOSE)[RequestID("page")]?.allFinish == true)
  }

  @Test func eventsBeforeEOSEAreDeliveredFirst() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a"))
    harness.receive(.event(subscriptionID: "rc-f1", event: Self.note))
    harness.receive(.event(subscriptionID: "rc-f1", event: Self.older))
    harness.receive(.eose(subscriptionID: "rc-f1", hints: nil))
    let order = harness.commands.compactMap { command -> String? in
      switch command {
      case .event: "event"
      case .finished: "finished"
      default: nil
      }
    }
    #expect(order == ["event", "event", "finished"])
  }

  @Test func eoseIdleTimeoutCountsOnlyRelayProgressAndEndsPartial() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a"))
    harness.advance(to: .seconds(10))
    harness.receive(.event(subscriptionID: "rc-f1", event: Self.note))
    #expect(harness.advance(to: .seconds(21)).isEmpty)
    let timeout = harness.advance(to: .seconds(22))
    #expect(RequestHarness.sent(timeout) == [.close(subscriptionID: "rc-f1")])
    #expect(RequestHarness.finished(timeout)[RequestID("a")] == RequestOutcome(ends: [.timedOut]))
    #expect(harness.machine.activeCount == 0)
  }

  @Test func aStreamThatTimesOutStaysOpenAsPartial() {
    var harness = RequestHarness()
    harness.send(Self.stream("live"))
    let timeout = harness.advance(to: .seconds(12))
    #expect(timeout.contains(.caughtUp(RequestID("live"), .timedOut)))
    #expect(RequestHarness.sent(timeout).isEmpty)
    #expect(harness.machine.activeCount == 1)
  }

  @Test func eventsOutsideTheFilterAreDropped() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a", [Filter(authors: [Self.author.publicKey], kinds: [7])]))
    let output = harness.receive(.event(subscriptionID: "rc-f1", event: Self.note))
    #expect(output == [.diagnostic(.eventOutsideFilter(subscriptionID: "rc-f1", Self.note.id))])
  }

  @Test func authRequiredHoldsTheRequestAndReplaysItOnce() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(Self.fetch("a"))
    harness.send(Self.fetch("b"))
    let refused = harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: sign in")))
    #expect(refused.contains(.authRequired))
    // The slot is free once the relay closed it.
    #expect(RequestHarness.reqIDs(refused) == ["rc-f2"])
    harness.receive(.eose(subscriptionID: "rc-f2", hints: nil))
    let replay = harness.send(.replayAfterAuth)
    #expect(RequestHarness.reqIDs(replay) == ["rc-f1"])
    let again = harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: still no")))
    #expect(!again.contains(.authRequired))
    #expect(
      RequestHarness.finished(again)[RequestID("a")]
        == RequestOutcome(ends: [.closed(RelayReason("auth-required: still no"))]))
  }

  @Test func failedAuthEndsTheHeldRequests() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a"))
    harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: x")))
    let failed = harness.send(.failAwaitingAuth(reason: "no signer"))
    #expect(RequestHarness.finished(failed)[RequestID("a")] == RequestOutcome(ends: [.refused("no signer")]))
  }

  @Test func rateLimitedHonoursTheRelayDelayAndClimbsTheLadder() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a"))
    let limited = harness.receive(
      .closed(subscriptionID: "rc-f1", reason: RelayReason("rate-limited: slow down", params: "5000")))
    #expect(RequestHarness.sent(limited).isEmpty)
    #expect(limited.contains(.schedule(.retry, at: .seconds(5))))
    #expect(RequestHarness.reqIDs(harness.advance(to: Instant(milliseconds: 4999))).isEmpty)
    #expect(RequestHarness.reqIDs(harness.advance(to: .seconds(5))) == ["rc-f1"])
    // Without a delay the ladder still waits: 2 s now (level 1), never at once.
    let second = harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("rate-limited: again")))
    #expect(second.contains(.schedule(.retry, at: .seconds(7))))
    #expect(harness.machine.learned.rateLevel["REQ"] == 2)
    harness.advance(to: .seconds(7))
    let done = harness.receive(.eose(subscriptionID: "rc-f1", hints: nil))
    #expect(harness.machine.learned.rateLevel["REQ"] == nil)
    #expect(done.contains { if case .persistLearned = $0 { true } else { false } })
  }

  @Test func rateLimitedHoldsEveryMessageOfThatType() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(Self.fetch("a"))
    harness.send(Self.fetch("b"))
    let limited = harness.receive(
      .closed(subscriptionID: "rc-f1", reason: RelayReason("rate-limited: slow down", params: "60000")))
    // The slot is free, but no REQ may go out for 60 s: not the queued one, not a new one.
    #expect(RequestHarness.reqIDs(limited).isEmpty)
    #expect(RequestHarness.reqIDs(harness.send(Self.fetch("c"))).isEmpty)
    // Other message types are not held: a COUNT takes the free slot at once.
    let count = harness.send(
      .submit(RequestSpec(id: RequestID("n"), mode: .fetch, operation: .count, filters: [Self.notes])))
    #expect(RequestHarness.sent(count) == [.count(subscriptionID: "rc-c4", filters: [Self.notes])])
    harness.receive(.count(subscriptionID: "rc-c4", result: CountResult(count: 1)))
    #expect(RequestHarness.reqIDs(harness.advance(to: Instant(milliseconds: 59_999))).isEmpty)
    #expect(RequestHarness.reqIDs(harness.advance(to: .seconds(60))).count == 1)
  }

  @Test func aRateLimitedPublishHoldsLaterPublishes() {
    var harness = RequestHarness()
    let first = Self.author.sign(createdAt: 1_700_000_200, kind: 1, content: "first synthetic publish")
    let second = Self.author.sign(createdAt: 1_700_000_201, kind: 1, content: "second synthetic publish")
    harness.send(.publish(first))
    harness.receive(.ok(eventID: first.id, accepted: false, reason: RelayReason("rate-limited: wait", params: "10000")))
    let later = harness.send(.publish(second))
    #expect(RequestHarness.sent(later).isEmpty)
    // A REQ is another message type and goes out.
    #expect(RequestHarness.reqIDs(harness.send(Self.fetch("a"))) == ["rc-f1"])
    let resent = RequestHarness.sent(harness.advance(to: .seconds(10)))
    #expect(resent == [.event(first), .event(second)])
  }

  @Test func tooManySubscriptionsLowersTheCapAndRetriesUnderIt() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 5))
    for name in ["a", "b", "c", "d"] { harness.send(Self.fetch(name)) }
    let refused = harness.receive(
      .closed(subscriptionID: "rc-f4", reason: RelayReason("error: too many concurrent REQs")))
    #expect(harness.machine.learned.concurrencyCap == 3)
    #expect(refused.contains(.persistLearned(harness.machine.learned)))
    harness.receive(.eose(subscriptionID: "rc-f1", hints: nil))
    #expect(RequestHarness.reqIDs(harness.advance(to: .seconds(1))) == ["rc-f4"])
    #expect(harness.machine.activeCount == 3)
  }

  @Test func otherClosedReasonsAreNotRetriedAndARepeatedShapeStops() {
    var harness = RequestHarness()
    for round in 1...3 {
      harness.send(Self.fetch("r\(round)"))
      let closed = harness.receive(
        .closed(subscriptionID: "rc-f\(round)", reason: RelayReason("blocked: filter too broad")))
      #expect(RequestHarness.sent(closed).isEmpty)
      #expect(RequestHarness.finished(closed)[RequestID("r\(round)")]?.ends.first?.isEOSE == false)
    }
    let refused = harness.send(Self.fetch("r4"))
    #expect(RequestHarness.sent(refused).isEmpty)
    #expect(refused.contains(.diagnostic(.planningRefused(RequestID("r4"), .refusedShape(Self.notes.shape)))))
  }

  @Test func aWriteOnlyRelayLeavesReadPlans() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(Self.fetch("a"))
    harness.send(Self.fetch("b"))
    let closed = harness.receive(
      .closed(subscriptionID: "rc-f1", reason: RelayReason("restricted: this relay is write-only")))
    #expect(harness.machine.learned.classes == [.writeOnly])
    #expect(RequestHarness.finished(closed).keys.sorted() == [RequestID("a"), RequestID("b")])
    #expect(RequestHarness.sent(closed).isEmpty)
  }

  @Test func noticesAreSurfacedAndOneNamingARequestEndsIt() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a"))
    let unrelated = harness.receive(.notice("welcome to this synthetic relay"))
    #expect(unrelated == [.diagnostic(.notice("welcome to this synthetic relay"))])
    let named = harness.receive(.notice("ERROR: bad filter in rc-f1"))
    #expect(RequestHarness.sent(named) == [.close(subscriptionID: "rc-f1")])
    #expect(
      RequestHarness.finished(named)[RequestID("a")] == RequestOutcome(ends: [.refused("ERROR: bad filter in rc-f1")]))
  }

  @Test func aNoticeAboutAnUnknownMessageEndsTheWaitingCount() {
    var harness = RequestHarness()
    harness.send(Self.fetch("plain"))
    harness.send(.submit(RequestSpec(id: RequestID("count"), mode: .fetch, operation: .count, filters: [Self.notes])))
    #expect(RequestHarness.sent(harness.commands).last == .count(subscriptionID: "rc-c2", filters: [Self.notes]))
    let notice = harness.receive(.notice("ERROR: unknown message type COUNT"))
    #expect(RequestHarness.finished(notice).keys.sorted() == [RequestID("count")])
    #expect(harness.machine.activeSubscriptionIDs == ["rc-f1"])
  }

  @Test func countAnswersReleaseTheSlot() {
    var harness = RequestHarness()
    harness.send(.submit(RequestSpec(id: RequestID("n"), mode: .fetch, operation: .count, filters: [Self.notes])))
    let answer = harness.receive(.count(subscriptionID: "rc-c1", result: CountResult(count: 42)))
    #expect(RequestHarness.finished(answer)[RequestID("n")] == RequestOutcome(ends: [.counted(CountResult(count: 42))]))
    #expect(harness.machine.activeCount == 0)
  }

  @Test func disconnectRequeuesStreamsAndInterruptsFetches() {
    var harness = RequestHarness()
    harness.send(Self.stream("live"))
    harness.send(Self.fetch("page"))
    let down = harness.send(.disconnected)
    #expect(RequestHarness.finished(down)[RequestID("page")] == RequestOutcome(ends: [.interrupted]))
    #expect(harness.machine.activeCount == 0)
    let up = harness.send(.connected)
    #expect(RequestHarness.reqIDs(up) == ["rc-s1"])
  }

  @Test func publishesWaitForAuthAndAreReplayedOnce() {
    var harness = RequestHarness()
    harness.send(.publish(Self.note))
    #expect(RequestHarness.sent(harness.commands) == [.event(Self.note)])
    let refused = harness.receive(.ok(eventID: Self.note.id, accepted: false, reason: RelayReason("auth-required: x")))
    #expect(refused.contains(.authRequired))
    #expect(RequestHarness.sent(harness.send(.replayAfterAuth)) == [.event(Self.note)])
    let accepted = harness.receive(.ok(eventID: Self.note.id, accepted: true, reason: RelayReason("")))
    #expect(accepted.contains(.published(Self.note.id, accepted: true, reason: RelayReason(""))))
  }

  @Test func theProbeUsesAFreeSlotOrAsksForAPing() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    let probe = harness.send(.probe)
    #expect(RequestHarness.reqIDs(probe) == ["rc-p1"])
    let answered = harness.receive(.eose(subscriptionID: "rc-p1", hints: nil))
    #expect(answered.contains(.probeAnswered))
    #expect(RequestHarness.sent(answered) == [.close(subscriptionID: "rc-p1")])
    harness.send(Self.stream("live"))
    #expect(harness.send(.probe).contains(.probeUnavailable))
  }

  @Test func demandFollowsOutstandingWork() {
    var harness = RequestHarness()
    #expect(harness.send(Self.fetch("a")).contains(.demand(true)))
    #expect(harness.receive(.eose(subscriptionID: "rc-f1", hints: nil)).contains(.demand(false)))
    harness.send(Self.stream("live"))
    let cancelled = harness.send(.cancel(RequestID("live")))
    #expect(RequestHarness.sent(cancelled) == [.close(subscriptionID: "rc-s2")])
    #expect(RequestHarness.finished(cancelled)[RequestID("live")] == RequestOutcome(ends: [.cancelled]))
    #expect(cancelled.contains(.demand(false)))
  }
}
