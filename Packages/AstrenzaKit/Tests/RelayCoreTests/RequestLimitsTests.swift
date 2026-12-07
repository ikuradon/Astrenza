import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// Rate limits, concurrency refusals and the per-filter memory.
struct RequestLimitsTests {
  @Test func rateLimitedHonoursTheRelayDelayAndClimbsTheLadder() {
    var harness = RequestHarness()
    harness.send(RequestMachineTests.fetch("a"))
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
    harness.send(RequestMachineTests.fetch("a"))
    harness.send(RequestMachineTests.fetch("b"))
    let limited = harness.receive(
      .closed(subscriptionID: "rc-f1", reason: RelayReason("rate-limited: slow down", params: "60000")))
    // The slot is free, but no REQ may go out for 60 s: not the queued one, not a new one.
    #expect(RequestHarness.reqIDs(limited).isEmpty)
    #expect(RequestHarness.reqIDs(harness.send(RequestMachineTests.fetch("c"))).isEmpty)
    // Other message types are not held: a COUNT takes the free slot at once.
    let count = harness.send(
      .submit(RequestSpec(id: RequestID("n"), mode: .fetch, operation: .count, filters: [RequestMachineTests.notes])))
    #expect(RequestHarness.sent(count) == [.count(subscriptionID: "rc-c4", filters: [RequestMachineTests.notes])])
    harness.receive(.count(subscriptionID: "rc-c4", result: CountResult(count: 1)))
    #expect(RequestHarness.reqIDs(harness.advance(to: Instant(milliseconds: 59_999))).isEmpty)
    #expect(RequestHarness.reqIDs(harness.advance(to: .seconds(60))).count == 1)
  }

  @Test func aRateLimitedPublishHoldsLaterPublishes() {
    var harness = RequestHarness()
    let first = RequestMachineTests.author.sign(createdAt: 1_700_000_200, kind: 1, content: "first synthetic publish")
    let second = RequestMachineTests.author.sign(createdAt: 1_700_000_201, kind: 1, content: "second synthetic publish")
    harness.send(.publish(first))
    harness.receive(.ok(eventID: first.id, accepted: false, reason: RelayReason("rate-limited: wait", params: "10000")))
    let later = harness.send(.publish(second))
    #expect(RequestHarness.sent(later).isEmpty)
    // A REQ is another message type and goes out.
    #expect(RequestHarness.reqIDs(harness.send(RequestMachineTests.fetch("a"))) == ["rc-f1"])
    let resent = RequestHarness.sent(harness.advance(to: .seconds(10)))
    #expect(resent == [.event(first), .event(second)])
  }

  @Test func tooManySubscriptionsLowersTheCapAndRetriesUnderIt() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 5))
    for name in ["a", "b", "c", "d"] { harness.send(RequestMachineTests.fetch(name)) }
    let refused = harness.receive(
      .closed(subscriptionID: "rc-f4", reason: RelayReason("error: too many concurrent REQs")))
    #expect(harness.machine.learned.concurrencyCap == 3)
    #expect(refused.contains(.persistLearned(harness.machine.learned)))
    harness.receive(.eose(subscriptionID: "rc-f1", hints: nil))
    #expect(RequestHarness.reqIDs(harness.advance(to: .seconds(1))) == ["rc-f4"])
    #expect(harness.machine.activeCount == 3)
  }

  @Test(arguments: [
    "invalid: too many filters", "error: too many requests, slow down", "blocked: too many REQ messages",
  ])
  func tooManyOfSomethingElseIsNotAConcurrencyRefusal(_ text: String) {
    #expect(!RefusalText.isTooManySubscriptions(text))
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 5))
    harness.send(RequestMachineTests.fetch("a"))
    harness.send(RequestMachineTests.fetch("b"))
    let closed = harness.receive(.closed(subscriptionID: "rc-f2", reason: RelayReason(text)))
    #expect(harness.machine.learned.concurrencyCap == nil)
    #expect(RequestHarness.finished(closed)[RequestID("b")] != nil, "ends instead of being resent")
    let notice = harness.receive(.notice(text))
    #expect(harness.machine.learned.concurrencyCap == nil)
    #expect(RequestHarness.sent(notice).isEmpty)
  }

  @Test(arguments: [
    "error: too many subscriptions", "error: too many concurrent REQs", "ERROR: max_subscriptions reached",
  ])
  func concurrencyWordingIsRecognised(_ text: String) {
    #expect(RefusalText.isTooManySubscriptions(text))
  }

  @Test func aConcurrencyNoticeAtTheFloorWaitsLongerEachTimeAndGivesUp() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(RequestMachineTests.fetch("a"))
    var sentAt: [Int64] = [0]
    var finished: RequestOutcome?
    for _ in 0..<50 {
      // The relay refuses at once, every time, by NOTICE.
      let output = harness.receive(.notice("error: too many concurrent REQs"))
      if let outcome = RequestHarness.finished(output)[RequestID("a")] {
        finished = outcome
        break
      }
      #expect(RequestHarness.reqIDs(output).isEmpty, "never resent in the same step")
      guard let next = harness.clock.nextDeadline else { break }
      let resent = harness.advance(to: next)
      if !RequestHarness.reqIDs(resent).isEmpty { sentAt.append(next.milliseconds) }
    }
    let gaps = zip(sentAt.dropFirst(), sentAt).map { $0 - $1 }
    #expect(gaps == gaps.sorted() && Set(gaps).count == gaps.count, "growing delays: \(gaps)")
    #expect(sentAt.count == RequestConfig().concurrencyRefusalLimit)
    #expect(finished == RequestOutcome(ends: [.refused("error: too many concurrent REQs")]))
  }

  @Test func aConcurrencyClosedAtTheFloorGivesUpToo() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(RequestMachineTests.fetch("a"))
    var outcome: RequestOutcome?
    for _ in 0..<50 where outcome == nil {
      let id = RequestHarness.reqIDs(harness.commands).last ?? ""
      let output = harness.receive(.closed(subscriptionID: id, reason: RelayReason("error: too many subscriptions")))
      outcome = RequestHarness.finished(output)[RequestID("a")]
      if let next = harness.clock.nextDeadline { harness.advance(to: next) }
    }
    #expect(RequestHarness.reqIDs(harness.commands).count == RequestConfig().concurrencyRefusalLimit)
    #expect(outcome?.ends.first?.isEOSE == false)
  }

  @Test func otherClosedReasonsAreNotRetriedAndARepeatedShapeStops() {
    var harness = RequestHarness()
    for round in 1...3 {
      harness.send(RequestMachineTests.fetch("r\(round)"))
      let closed = harness.receive(
        .closed(subscriptionID: "rc-f\(round)", reason: RelayReason("blocked: filter too broad")))
      #expect(RequestHarness.sent(closed).isEmpty)
      #expect(RequestHarness.finished(closed)[RequestID("r\(round)")]?.ends.first?.isEOSE == false)
    }
    let refused = harness.send(RequestMachineTests.fetch("r4"))
    #expect(RequestHarness.sent(refused).isEmpty)
    #expect(
      refused.contains(.diagnostic(.planningRefused(RequestID("r4"), .refusedShape(RequestMachineTests.notes.shape)))))
  }

  @Test func aWriteOnlyRelayLeavesReadPlans() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(RequestMachineTests.fetch("a"))
    harness.send(RequestMachineTests.fetch("b"))
    let closed = harness.receive(
      .closed(subscriptionID: "rc-f1", reason: RelayReason("restricted: this relay is write-only")))
    #expect(harness.machine.learned.classes == [.writeOnly])
    #expect(RequestHarness.finished(closed).keys.sorted() == [RequestID("a"), RequestID("b")])
    #expect(RequestHarness.sent(closed).isEmpty)
  }
}
