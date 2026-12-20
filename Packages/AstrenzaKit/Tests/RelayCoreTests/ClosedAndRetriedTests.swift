import AstrenzaCore
import NostrKit
import Testing

@testable import RelayCore

/// A CLOSED the transport answers by sending the chunk again is reported (`closedAndRetried`), so a caller that backs
/// off on a CLOSED learns of it although the request goes on; a CLOSED that ends the chunk is reported by its end, and
/// an AUTH challenge alone is no CLOSED.
struct ClosedAndRetriedTests {
  static func retried(_ commands: [RequestCommand]) -> [RequestID] {
    commands.compactMap { if case .closedAndRetried(let id, _) = $0 { id } else { nil } }
  }

  @Test func aTooManySubscriptionsCloseThatIsSentAgainIsReported() {
    var harness = RequestHarness(information: RelayInformation(maxSubscriptions: 5))
    for name in ["a", "b", "c", "d"] { harness.send(RequestMachineTests.fetch(name)) }
    let refused = harness.receive(
      .closed(subscriptionID: "rc-f4", reason: RelayReason("error: too many concurrent REQs")))
    #expect(Self.retried(refused) == [RequestID("d")])
    #expect(RequestHarness.finished(refused).isEmpty)
  }

  @Test func anAuthRequiredCloseIsReportedUntilTheReplayIsClosedForGood() {
    var harness = RequestHarness()
    harness.send(RequestMachineTests.fetch("a"))
    let refused = harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: sign in")))
    #expect(Self.retried(refused) == [RequestID("a")])
    harness.send(.replayAfterAuth)
    let again = harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: still no")))
    #expect(Self.retried(again).isEmpty)
    #expect(RequestHarness.finished(again)[RequestID("a")] != nil)
  }

  @Test func aCloseThatEndsTheRequestIsNotReportedAsSentAgain() {
    var harness = RequestHarness()
    harness.send(RequestMachineTests.fetch("a"))
    let closed = harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("error: shutting down")))
    #expect(Self.retried(closed).isEmpty)
    #expect(RequestHarness.finished(closed)[RequestID("a")] != nil)
  }

  @Test func anAuthChallengeAloneReportsNoClose() {
    var session = SessionTests.session()
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(
      .submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [SessionTests.filter])), now: .zero)
    let challenged = session.handle(.received(.auth(challenge: "challenge-1")), now: .seconds(1))
    #expect(!challenged.contains { if case .closedAndRetried = $0 { true } else { false } })
    let refused = session.handle(
      .received(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: please"))), now: .seconds(2))
    #expect(refused.contains(.closedAndRetried(RequestID("a"), RelayReason("auth-required: please"))))
  }
}
