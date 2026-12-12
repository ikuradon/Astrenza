import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// The stream reports the sync's live coverage reads (decision 0002, "Live coverage"): served only once every chunk
/// answered EOSE since it was last sent, interrupted whenever one chunk stops being served.
struct StreamServedTests {
  static let first = TestSigner(label: "relaycore-served-a").publicKey
  static let second = TestSigner(label: "relaycore-served-b").publicKey
  static let filters = [Filter(authors: [first], kinds: [1]), Filter(authors: [second], kinds: [1])]
  static let live = RequestID("live")

  static func twoChunks() -> RequestHarness {
    var harness = RequestHarness(information: RelayInformation(maxFilters: 1))
    harness.send(.submit(RequestSpec(id: live, mode: .stream, filters: filters)))
    return harness
  }

  static func served(_ commands: [RequestCommand]) -> Int {
    commands.count { $0 == .streamServed(live, []) }
  }

  static func interruptions(_ commands: [RequestCommand]) -> [RelayReason?] {
    commands.compactMap { if case .streamInterrupted(live, let reason) = $0 { reason } else { nil } }
  }

  @Test func aStreamIsServedOnlyOnceEveryChunkAnsweredEOSE() {
    var harness = Self.twoChunks()
    #expect(RequestHarness.reqIDs(harness.commands) == ["rc-s1", "rc-s2"])
    #expect(Self.served(harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))) == 0)
    #expect(Self.served(harness.receive(.eose(subscriptionID: "rc-s2", hints: nil))) == 1)
    // A repeated EOSE is no new send.
    #expect(Self.served(harness.receive(.eose(subscriptionID: "rc-s2", hints: nil))) == 0)
  }

  @Test func aChunkThatOnlyTimedOutLeavesTheStreamUnserved() {
    var harness = Self.twoChunks()
    harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    let timeout = harness.advance(to: .seconds(12))
    #expect(timeout.contains(.caughtUp(Self.live, .timedOut)))
    #expect(Self.served(harness.commands) == 0)
    #expect(Self.served(harness.receive(.eose(subscriptionID: "rc-s2", hints: nil))) == 1)
  }

  @Test func aConnectionLossInterruptsAServedStreamAndTheResendIsServedAgain() {
    var harness = Self.twoChunks()
    harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    harness.receive(.eose(subscriptionID: "rc-s2", hints: nil))
    let lost = harness.send(.disconnected)
    #expect(Self.interruptions(lost) == [nil, nil])
    harness.send(.connected)
    harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    #expect(Self.served(harness.receive(.eose(subscriptionID: "rc-s2", hints: nil))) == 1)
    #expect(Self.served(harness.commands) == 2)
  }

  @Test func aClosedChunkInterruptsTheStreamWithTheRelaysReasonAndTheOtherChunkStaysOpen() {
    var harness = Self.twoChunks()
    harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    harness.receive(.eose(subscriptionID: "rc-s2", hints: nil))
    let closed = harness.receive(.closed(subscriptionID: "rc-s1", reason: RelayReason("error: shutting down")))
    #expect(Self.interruptions(closed) == [RelayReason("error: shutting down")])
    #expect(RequestHarness.finished(closed).isEmpty)
    #expect(harness.machine.activeSubscriptionIDs == ["rc-s2"])
    // The chunk that ended is never served again, so neither is the stream.
    harness.receive(.eose(subscriptionID: "rc-s2", hints: nil))
    #expect(Self.served(harness.commands) == 1)
  }

  /// The hints of every chunk's EOSE of the current send come with the report, each once: an `auth` hint on one chunk
  /// says the relay may have sent an unauthenticated reader less of the stream.
  @Test func theReportCarriesTheHintsOfEveryChunksEOSE() {
    var harness = Self.twoChunks()
    harness.receive(.eose(subscriptionID: "rc-s1", hints: [.auth]))
    let served = harness.receive(.eose(subscriptionID: "rc-s2", hints: [.finish, .auth]))
    #expect(served.contains(.streamServed(Self.live, [.auth, .finish])))
    harness.send(.disconnected)
    harness.send(.connected)
    harness.receive(.eose(subscriptionID: "rc-s1", hints: nil))
    #expect(harness.receive(.eose(subscriptionID: "rc-s2", hints: nil)).contains(.streamServed(Self.live, [])))
  }

  @Test func fetchesReportNeitherServedNorInterrupted() {
    var harness = RequestHarness()
    harness.send(.submit(RequestSpec(id: Self.live, mode: .fetch, filters: Self.filters)))
    harness.receive(.closed(subscriptionID: "rc-f1", reason: RelayReason("error: shutting down")))
    #expect(Self.served(harness.commands) == 0)
    #expect(Self.interruptions(harness.commands).isEmpty)
  }
}
