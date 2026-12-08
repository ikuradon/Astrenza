import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import FakeRelay

struct FakeRelayTests {
  static let url = RelayURL("wss://fake.example")
  static let author = TestSigner(label: "fakerelay-author")
  static let reader = TestSigner(label: "fakerelay-reader")
  static let notes = Filter(authors: [author.publicKey], kinds: [1])

  static func history(_ seconds: [Int64]) -> [Event] {
    seconds.enumerated().map { index, second in author.sign(createdAt: second, kind: 1, content: "fake \(index)") }
  }

  static func relay(_ configure: (inout FakeRelayConfig) -> Void = { _ in }, events: [Event] = []) -> FakeRelay {
    var config = FakeRelayConfig(url: url)
    configure(&config)
    var relay = FakeRelay(config: config, events: events)
    _ = relay.connect()
    return relay
  }

  static func eventIDs(_ messages: [RelayMessage]) -> [EventID] {
    messages.compactMap { if case .event(_, let event) = $0 { event.id } else { nil } }
  }

  @Test func answersNewestFirstWithLimitThenEOSE() {
    let events = Self.history([100, 300, 200, 300])
    var relay = Self.relay(events: events)
    var limited = Self.notes
    limited.limit = 3
    let messages = relay.receive(.req(subscriptionID: "s", filters: [limited])).messages
    let expected = events.sorted(by: Event.listedBefore).prefix(3).map(\.id)
    #expect(Self.eventIDs(messages) == Array(expected))
    #expect(messages.last == .eose(subscriptionID: "s", hints: nil))
  }

  @Test func aSilentCapReturnsFewerThanLimitAndHintsAreTruthful() {
    var relay = Self.relay(
      {
        $0.silentCap = 2
        $0.sendsHints = true
      }, events: Self.history([1, 2, 3, 4]))
    var filter = Self.notes
    filter.limit = 10
    let capped = relay.receive(.req(subscriptionID: "a", filters: [filter])).messages
    #expect(Self.eventIDs(capped).count == 2)
    #expect(capped.last == .eose(subscriptionID: "a", hints: [.more]))
    filter.until = 1
    let rest = relay.receive(.req(subscriptionID: "b", filters: [filter])).messages
    #expect(rest.last == .eose(subscriptionID: "b", hints: [.finish]))
  }

  @Test func liveSubscriptionsGetNewEventsUntilClosed() {
    var relay = Self.relay()
    _ = relay.receive(.req(subscriptionID: "live", filters: [Self.notes]))
    let new = Self.author.sign(createdAt: 500, kind: 1, content: "fresh")
    #expect(relay.publish(new) == [.event(subscriptionID: "live", event: new)])
    _ = relay.receive(.close(subscriptionID: "live"))
    #expect(relay.publish(Self.author.sign(createdAt: 501, kind: 1, content: "later")).isEmpty)
  }

  @Test func maxSubscriptionsIsEnforcedAndCounted() {
    var relay = Self.relay { $0.maxSubscriptions = 1 }
    _ = relay.receive(.req(subscriptionID: "a", filters: [Self.notes]))
    let refused = relay.receive(.req(subscriptionID: "b", filters: [Self.notes])).messages
    #expect(refused == [.closed(subscriptionID: "b", reason: RelayReason("error: too many subscriptions"))])
    #expect(relay.overLimitREQs == 1)
    // Replacing an open subscription id is not a new subscription.
    #expect(relay.receive(.req(subscriptionID: "a", filters: [Self.notes])).messages.last?.type == "EOSE")
    #expect(relay.peakSubscriptions == 1)
  }

  @Test func authRequiredRefusesUntilAValidAuthArrives() {
    var relay = Self.relay {
      $0.authRequiredForReads = true
      $0.challengeOnConnect = true
    }
    let challenge = relay.challenge ?? ""
    let refused = relay.receive(.req(subscriptionID: "a", filters: [Self.notes])).messages
    #expect(refused == [.closed(subscriptionID: "a", reason: RelayReason("auth-required: sign in to read"))])
    let wrong = Self.reader.sign(
      createdAt: 1, kind: 22242, tags: [["relay", Self.url.string], ["challenge", "other"]], content: "")
    #expect(relay.receive(.auth(wrong)).messages.first?.type == "OK")
    #expect(relay.authenticated.isEmpty)
    let good = Self.reader.sign(
      createdAt: 1, kind: 22242, tags: [["relay", Self.url.string], ["challenge", challenge]], content: "")
    #expect(relay.receive(.auth(good)).messages == [.ok(eventID: good.id, accepted: true, reason: RelayReason(""))])
    #expect(relay.receive(.req(subscriptionID: "a", filters: [Self.notes])).messages.last?.type == "EOSE")
    #expect(relay.unpromptedAuths == 0)
  }

  @Test func writesNeedAuthWhenConfigured() {
    var relay = Self.relay { $0.authRequiredForWrites = true }
    let event = Self.author.sign(createdAt: 1, kind: 1, content: "w")
    // Without a challenge on connect, the challenge comes with the first refusal, once.
    let refusal = RelayMessage.ok(
      eventID: event.id, accepted: false, reason: RelayReason("auth-required: sign in to write"))
    #expect(relay.receive(.event(event)).messages == [.auth(challenge: relay.challenge ?? ""), refusal])
    #expect(relay.receive(.event(event)).messages == [refusal])
  }

  @Test func rateLimitsEveryNthREQ() {
    var relay = Self.relay {
      $0.rateLimitEvery = 2
      $0.rateLimitParams = "1500"
    }
    #expect(relay.receive(.req(subscriptionID: "a", filters: [Self.notes])).messages.last?.type == "EOSE")
    let limited = relay.receive(.req(subscriptionID: "b", filters: [Self.notes])).messages
    #expect(limited == [.closed(subscriptionID: "b", reason: RelayReason("rate-limited: slow down", params: "1500"))])
  }

  @Test func noticesForUnknownMessagesAndUnrelatedNotices() {
    var relay = Self.relay {
      $0.unknownMessageTypes = ["COUNT"]
      $0.unrelatedNoticeEvery = 2
    }
    #expect(
      relay.receive(.count(subscriptionID: "c", filters: [Self.notes])).messages
        == [.notice("ERROR: unknown message type COUNT")])
    let second = relay.receive(.close(subscriptionID: "x")).messages
    #expect(second == [.notice("synthetic notice 2: nothing to do with you")])
  }

  @Test func countRefusesFiltersThatCouldMatchDMs() {
    var relay = Self.relay(events: Self.history([1, 2]))
    #expect(
      relay.receive(.count(subscriptionID: "c", filters: [Self.notes])).messages
        == [.count(subscriptionID: "c", result: CountResult(count: 2))])
    #expect(
      relay.receive(.count(subscriptionID: "d", filters: [Filter(kinds: [1, 4])])).messages.first?.type == "CLOSED")
    #expect(relay.receive(.count(subscriptionID: "e", filters: [Filter()])).messages.first?.type == "CLOSED")
  }

  @Test func faultsRefuseNeverAnswerAndDrop() {
    var refusing = Self.relay { $0.refuseAllReason = "blocked: not today" }
    #expect(refusing.receive(.req(subscriptionID: "a", filters: [Self.notes])).messages.first?.type == "CLOSED")
    var silent = Self.relay { $0.neverAnswer = true }
    #expect(silent.receive(.req(subscriptionID: "a", filters: [Self.notes])).messages.isEmpty)
    #expect(silent.subscriptions.count == 1)
    var dropping = Self.relay { $0.dropAfterMessages = 1 }
    _ = dropping.receive(.req(subscriptionID: "a", filters: [Self.notes]))
    #expect(dropping.receive(.close(subscriptionID: "a")) == FakeRelayOutput(closeCode: 1006))
    #expect(!dropping.connected)
  }

  @Test func aMessageOverMaxMessageLengthIsRefusedAndAdvertised() {
    var relay = Self.relay({ $0.maxMessageLength = 60 }, events: Self.history([100]))
    #expect(relay.config.information.maxMessageLength == 60)
    let long = relay.receive(.req(subscriptionID: "s", filters: [Self.notes])).messages
    #expect(long == [.notice("error: message too large")])
    #expect(relay.subscriptions.isEmpty)
    let short = relay.receive(.req(subscriptionID: "s", filters: [Filter(kinds: [1])])).messages
    #expect(Self.eventIDs(short).count == 1)
  }

  @Test func sameSecondTiesAreOrderedById() {
    let events = Self.history([100, 100, 100])
    var relay = Self.relay(events: events)
    let ids = Self.eventIDs(relay.receive(.req(subscriptionID: "s", filters: [Self.notes])).messages)
    #expect(ids == events.map(\.id).sorted())
  }

  @Test func aLimitInsideOneSecondKeepsTheLowestIDs() {
    let events = Self.history([100, 100, 100, 100])
    var relay = Self.relay(events: events)
    var limited = Self.notes
    limited.limit = 2
    let ids = Self.eventIDs(relay.receive(.req(subscriptionID: "s", filters: [limited])).messages)
    #expect(ids == Array(events.map(\.id).sorted().prefix(2)))
  }
}
