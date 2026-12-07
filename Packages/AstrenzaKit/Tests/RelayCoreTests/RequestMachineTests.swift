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
    // Events after the timeout do not start another one, and the relay's late EOSE still counts.
    harness.receive(.event(subscriptionID: "rc-s1", event: Self.note))
    #expect(!harness.advance(to: .seconds(30)).contains(.caughtUp(RequestID("live"), .timedOut)))
    let late = harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    #expect(late.contains(.caughtUp(RequestID("live"), .eose(hints: nil))))
    #expect(harness.receive(.eose(subscriptionID: "rc-s1", hints: nil)).isEmpty)
  }

  @Test func negentropyRequestsAreRefusedUntilM2c() {
    var harness = RequestHarness()
    let output = harness.send(
      .submit(RequestSpec(id: RequestID("neg"), mode: .fetch, operation: .negentropy, filters: [Self.notes])))
    #expect(RequestHarness.sent(output).isEmpty)
    #expect(
      RequestHarness.finished(output)[RequestID("neg")]
        == RequestOutcome(ends: [.refused("NIP-77 negentropy is not served before M2c")]))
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

  @Test func aNoticeNamingARequestBeforeAColonEndsIt() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a"))
    let named = harness.receive(.notice("ERROR on rc-f1: bad filter"))
    #expect(
      RequestHarness.finished(named)[RequestID("a")] == RequestOutcome(ends: [.refused("ERROR on rc-f1: bad filter")]))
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

  @Test func aFailedConnectAttemptEndsQueuedFetchesButKeepsStreams() {
    var harness = RequestHarness(connected: false)
    harness.send(Self.fetch("a"))
    harness.send(Self.stream("live"))
    let failed = harness.send(.connectAttemptFailed)
    #expect(RequestHarness.finished(failed) == [RequestID("a"): RequestOutcome(ends: [.interrupted])])
    harness.send(.connected)
    #expect(RequestHarness.reqIDs(harness.commands) == ["rc-s2"])
  }

  @Test func aRelayClosedForGoodEndsEverythingAndRefusesNewWork() {
    var harness = RequestHarness()
    harness.send(Self.fetch("a"))
    harness.send(Self.stream("live"))
    harness.send(.disconnected)
    let gone = harness.send(.closedForGood)
    #expect(RequestHarness.finished(gone)[RequestID("live")] == RequestOutcome(ends: [.interrupted]))
    let later = harness.send(Self.fetch("b"))
    #expect(RequestHarness.finished(later) == [RequestID("b"): RequestOutcome(ends: [.interrupted])])
    #expect(!harness.machine.hasWork)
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
