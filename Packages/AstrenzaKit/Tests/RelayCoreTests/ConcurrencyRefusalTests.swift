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
