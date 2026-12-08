import AstrenzaCore
import NostrKit
import Testing

@testable import RelayCore

/// The count of concurrency refusals that ends a subscription is per episode: an EOSE or a new connection starts over.
struct ConcurrencyRefusalTests {
  static let day = Interval.hours(24)

  /// The relay refuses the live stream once, the stream is sent again and gets its EOSE.
  static func refuseOnce(_ harness: inout RequestHarness) -> [RequestCommand] {
    let id = RequestHarness.reqIDs(harness.commands).last ?? ""
    var output = harness.receive(
      .closed(subscriptionID: id, reason: RelayReason("error: too many subscriptions")))
    if let next = harness.clock.nextDeadline { output += harness.advance(to: next) }
    let resent = RequestHarness.reqIDs(output).last ?? ""
    output += harness.receive(.eose(subscriptionID: resent, hints: nil))
    return output
  }

  @Test func oneRefusalADayWithAnEOSEBetweenKeepsTheStream() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(RequestMachineTests.stream("home"))
    harness.receive(.eose(subscriptionID: RequestHarness.reqIDs(harness.commands).last ?? "", hints: nil))
    for day in 1...(RequestConfig().concurrencyRefusalLimit + 1) {
      harness.advance(to: harness.clock.now + Self.day)
      let output = Self.refuseOnce(&harness)
      #expect(RequestHarness.finished(output)[RequestID("home")] == nil, "day \(day): the stream ended")
      #expect(RequestHarness.reqIDs(output).count == 1, "day \(day): sent again once")
    }
    #expect(harness.machine.subscriptions.values.contains { $0.request == RequestID("home") })
  }

  /// L5: a relay that answers EOSE and closes the same stream for concurrency at once, every time, does not get a REQ
  /// every second forever: an EOSE starts the count over only after the stream stayed open for a while.
  @Test func anEOSEFollowedAtOnceByARefusalStillEndsTheStream() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(RequestMachineTests.stream("home"))
    var sends = 1
    var ended = false
    for _ in 0..<50 where !ended {
      let id = RequestHarness.reqIDs(harness.commands).last ?? ""
      harness.receive(.eose(subscriptionID: id, hints: nil))
      let output = harness.receive(
        .closed(subscriptionID: id, reason: RelayReason("error: too many subscriptions")))
      ended = RequestHarness.finished(output)[RequestID("home")] != nil
      if let next = harness.clock.nextDeadline {
        sends += RequestHarness.reqIDs(harness.advance(to: next)).count
      }
    }
    #expect(ended)
    #expect(sends == RequestConfig().concurrencyRefusalLimit)
  }

  /// The other side of L5: open for the forgiving interval after its EOSE, the stream's earlier refusals no longer
  /// count, also when the refusal comes just at that interval.
  @Test func aStreamOpenForAMinuteAfterItsEOSEStartsItsRefusalsOver() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(RequestMachineTests.stream("home"))
    let forgiven = RequestConfig().concurrencyRefusalsForgivenAfter
    for round in 1...(RequestConfig().concurrencyRefusalLimit * 2) {
      let id = RequestHarness.reqIDs(harness.commands).last ?? ""
      harness.receive(.eose(subscriptionID: id, hints: nil))
      harness.advance(to: harness.clock.now + forgiven)
      let output = harness.receive(
        .closed(subscriptionID: id, reason: RelayReason("error: too many subscriptions")))
      #expect(RequestHarness.finished(output)[RequestID("home")] == nil, "round \(round): the stream ended")
      if let next = harness.clock.nextDeadline { harness.advance(to: next) }
    }
  }

  @Test func aRequeuedStreamStartsItsRefusalsOver() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 1))
    harness.send(RequestMachineTests.stream("home"))
    for round in 1...(RequestConfig().concurrencyRefusalLimit + 1) {
      // Refused once on each connection, which then drops before any EOSE.
      let id = RequestHarness.reqIDs(harness.commands).last ?? ""
      let output = harness.receive(
        .closed(subscriptionID: id, reason: RelayReason("error: too many subscriptions")))
      #expect(RequestHarness.finished(output)[RequestID("home")] == nil, "round \(round): the stream ended")
      harness.send(.disconnected)
      harness.send(.connected)
      if let next = harness.clock.nextDeadline { harness.advance(to: next) }
    }
    #expect(harness.machine.subscriptions.values.contains { $0.request == RequestID("home") })
  }
}
