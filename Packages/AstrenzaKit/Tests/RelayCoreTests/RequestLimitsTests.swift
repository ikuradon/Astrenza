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

  /// The request the relay rate-limited is named, with the relay's delay and the wait before it is sent again; a
  /// `rate-limited` without a delay has none of the relay's, and the ladder's wait.
  @Test func aRateLimitedCloseNamesItsRequestAndTheWait() {
    var harness = RequestHarness()
    harness.send(RequestMachineTests.fetch("a"))
    let limited = harness.receive(
      .closed(subscriptionID: "rc-f1", reason: RelayReason("rate-limited: slow down", params: "5000")))
    #expect(limited.contains(.rateLimited(RequestID("a"), RateLimit(relayDelay: .seconds(5), wait: .seconds(5)))))
    harness.advance(to: .seconds(5))
    let again = harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("rate-limited: again")))
    #expect(again.contains(.rateLimited(RequestID("a"), RateLimit(relayDelay: nil, wait: .seconds(2)))))
    #expect(!again.contains { if case .finished = $0 { true } else { false } }, "the request ended")
  }

  /// An event is tried again inside the connection, as a signer's requests are.
  private static let triesAgain: RequestConfig = {
    var config = RequestConfig()
    config.limitedPublishAttempts = 3
    return config
  }()

  /// A relay's delay is untrusted. One near `Int64.max` must not wrap into the past (the REQ would go out again at once
  /// for every CLOSED), and one of years must not hold a request or an event for as long: both wait an hour.
  @Test(arguments: ["9223372036854775807", "100000000000000"])
  func anAbsurdRelayDelayWaitsAnHour(_ delay: String) {
    var harness = RequestHarness(config: Self.triesAgain)
    harness.advance(to: .seconds(1))
    let note = RequestMachineTests.note
    harness.send(RequestMachineTests.fetch("a"))
    harness.send(.publish(note))
    let reason = RelayReason("rate-limited: x", params: delay)
    var early: [RequestCommand] = []
    for _ in 0..<5 {
      early += harness.receive(.closed(subscriptionID: "rc-f1", reason: reason))
      early += harness.receive(.ok(eventID: note.id, accepted: false, reason: reason))
    }
    let end = Instant.seconds(1) + .hours(1)
    early += harness.advance(to: end - .milliseconds(1))
    #expect(RequestHarness.sent(early).isEmpty)
    let due = RequestHarness.sent(harness.advance(to: end))
    #expect(due.count == 2)
    #expect(due.contains(.event(note)))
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
    var harness = RequestHarness(config: Self.triesAgain)
    let first = RequestMachineTests.author.sign(createdAt: 1_700_000_200, kind: 1, content: "first synthetic publish")
    let second = RequestMachineTests.author.sign(createdAt: 1_700_000_201, kind: 1, content: "second synthetic publish")
    harness.send(.publish(first))
    harness.receive(.ok(eventID: first.id, accepted: false, reason: RelayReason("rate-limited: wait", params: "10000")))
    let later = harness.send(.publish(second))
    #expect(RequestHarness.sent(later).isEmpty)
    // A REQ is another message type and goes out.
    #expect(RequestHarness.reqIDs(harness.send(RequestMachineTests.fetch("a"))) == ["rc-f1"])
    #expect(RequestHarness.sent(harness.advance(to: .seconds(10))) == [.event(first)])
    let accepted = harness.receive(.ok(eventID: first.id, accepted: true, reason: RelayReason("")))
    #expect(RequestHarness.sent(accepted) == [.event(second)])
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
    "invalid: too many filters in subscription", "error: too many tags, subscription refused",
    "invalid: too many filters in subscriptions", "error: too many tags for reqs",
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
    "error: too many open subscriptions", "rate-limited: Too Many Subscriptions",
    "error: too many active subscriptions", "blocked: too many active subscriptions", "too many active REQs",
    "error: too many open concurrent subscriptions",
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
        .closed(subscriptionID: "rc-f\(round)", reason: RelayReason("unsupported: filter too broad")))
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

  static func refuse(_ harness: inout RequestHarness, _ name: String, _ text: String) {
    harness.send(RequestMachineTests.fetch(name))
    let id = RequestHarness.reqIDs(harness.commands).last ?? ""
    harness.receive(.closed(subscriptionID: id, reason: RelayReason(text)))
  }

  @Test func errorClosesDoNotCountAgainstAShape() {
    var harness = RequestHarness()
    for round in 1...4 { Self.refuse(&harness, "e\(round)", "error: shutting down idle subscription") }
    #expect(harness.machine.learned.refusedShapes.isEmpty)
    #expect(RequestHarness.reqIDs(harness.send(RequestMachineTests.fetch("next"))).count == 1)
  }

  /// L6: `blocked:` refuses us (an IP, a pubkey, a paid relay), not the filter.
  @Test func blockedClosesDoNotCountAgainstAShape() {
    var harness = RequestHarness()
    for round in 1...4 { Self.refuse(&harness, "b\(round)", "blocked: filter too broad") }
    #expect(harness.machine.learned.refusedShapes.isEmpty)
    #expect(RequestHarness.reqIDs(harness.send(RequestMachineTests.fetch("next"))).count == 1)
  }

  /// L6: "blocked: too many active subscriptions" is a concurrency refusal: the stream is sent again under a lower cap
  /// instead of ending, and the shape is not counted.
  @Test func tooManyActiveSubscriptionsKeepsTheStream() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 3))
    harness.send(.submit(RequestSpec(id: RequestID("a"), mode: .stream, filters: [RequestMachineTests.notes])))
    harness.send(.submit(RequestSpec(id: RequestID("b"), mode: .stream, filters: [Filter(kinds: [7])])))
    let closed = harness.receive(
      .closed(subscriptionID: "rc-s2", reason: RelayReason("blocked: too many active subscriptions")))
    #expect(RequestHarness.finished(closed).isEmpty)
    #expect(harness.machine.learned.concurrencyCap == 1)
    #expect(harness.machine.learned.refusedShapes.isEmpty)
    harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    harness.send(.cancel(RequestID("a")))
    #expect(RequestHarness.reqIDs(harness.advance(to: .seconds(1))) == ["rc-s2"])
  }

  @Test func anEOSEForTheShapeResetsItsRefusals() {
    var harness = RequestHarness()
    Self.refuse(&harness, "r1", "unsupported: tag queries are busy")
    Self.refuse(&harness, "r2", "unsupported: tag queries are busy")
    harness.send(RequestMachineTests.fetch("ok"))
    harness.receive(.eose(subscriptionID: RequestHarness.reqIDs(harness.commands).last ?? "", hints: nil))
    #expect(harness.machine.learned.refusedShapes.isEmpty)
    Self.refuse(&harness, "r3", "unsupported: tag queries are busy")
    Self.refuse(&harness, "r4", "unsupported: tag queries are busy")
    #expect(RequestHarness.reqIDs(harness.send(RequestMachineTests.fetch("still"))).count == 1)
  }

  @Test(
    arguments: [
      ("unsupported: search is not supported, only ids and authors", nil),
      ("restricted: this is a search-only relay", RelayClass.searchOnly),
      ("restricted: only NIP-50 search queries are served", RelayClass.searchOnly),
      ("restricted: this relay is write-only", RelayClass.writeOnly),
      ("blocked: only paying members may read", nil),
    ] as [(String, RelayClass?)])
  func relayClassesNeedExplicitWording(_ text: String, _ expected: RelayClass?) {
    #expect(RefusalText.relayClass(text) == expected)
  }

  @Test func learnedEntriesExpire() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 4))
    for round in 1...3 { Self.refuse(&harness, "r\(round)", "unsupported: filter too broad") }
    for name in ["a", "b", "c"] {
      harness.send(.submit(RequestSpec(id: RequestID(name), mode: .stream, filters: [Filter(kinds: [7])])))
    }
    harness.receive(.closed(subscriptionID: "rc-s6", reason: RelayReason("error: too many subscriptions")))
    #expect(harness.machine.limits.maxSubscriptions == 2)
    #expect(harness.machine.learned.isRefused(RequestMachineTests.notes.shape))
    harness.advance(to: .zero + LearnedLimits.lifetime)
    let later = harness.send(RequestMachineTests.fetch("later"))
    #expect(harness.machine.limits.maxSubscriptions == 4)
    #expect(!harness.machine.learned.isRefused(RequestMachineTests.notes.shape))
    #expect(later.contains { if case .persistLearned = $0 { true } else { false } })
  }

  @Test func restoredEntriesWithoutATimeStartTheirLifetimeOnRestore() {
    var harness = RequestHarness()
    var learned = LearnedLimits()
    learned.classes = [.writeOnly]
    harness.send(.restoreLearned(learned))
    #expect(harness.machine.learned.learnedAt[.relayClass(.writeOnly)] == .zero)
  }
}
