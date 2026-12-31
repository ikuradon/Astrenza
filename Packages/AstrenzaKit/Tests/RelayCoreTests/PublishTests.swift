import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// Events on their way to one relay: one at a time, behind AUTH, and never sent for ever.
struct PublishTests {
  static let notes = (0..<3).map {
    RequestMachineTests.author.sign(createdAt: 1_700_000_300 + Int64($0), kind: 1, content: "synthetic publish \($0)")
  }

  static func published(_ commands: [RequestCommand]) -> [EventID: RelayReason] {
    var refused: [EventID: RelayReason] = [:]
    for case .published(let id, false, let reason) in commands { refused[id] = reason }
    return refused
  }

  static func ok(_ event: Event) -> RelayMessage {
    .ok(eventID: event.id, accepted: true, reason: RelayReason(""))
  }

  @Test func theOtherEventsWaitUntilAuthLetTheFirstOneThrough() {
    var harness = RequestHarness()
    for note in Self.notes { harness.send(.publish(note)) }
    #expect(RequestHarness.sent(harness.commands) == [.event(Self.notes[0])])
    let refused = harness.receive(
      .ok(eventID: Self.notes[0].id, accepted: false, reason: RelayReason("auth-required: x")))
    #expect(refused.contains(.authRequired))
    #expect(RequestHarness.sent(refused).isEmpty, "nothing more goes out before the AUTH")
    #expect(RequestHarness.sent(harness.send(.replayAfterAuth)) == [.event(Self.notes[0])])
    #expect(RequestHarness.sent(harness.receive(Self.ok(Self.notes[0]))) == [.event(Self.notes[1])])
  }

  /// A relay that drops every connection before its OK gets each event three times, and each has one answer.
  @Test func anEventTheRelayDropsEachTimeIsReportedAndTheNextOneTried() {
    var harness = RequestHarness()
    harness.send(.publish(Self.notes[0]))
    harness.send(.publish(Self.notes[1]))
    var sent: [ClientMessage] = RequestHarness.sent(harness.commands)
    for _ in 0..<2 {
      #expect(Self.published(harness.send(.disconnected)).isEmpty)
      sent += RequestHarness.sent(harness.send(.connected))
    }
    #expect(sent == Array(repeating: .event(Self.notes[0]), count: 3))
    let dropped = Self.published(harness.send(.disconnected))
    #expect(dropped.keys.elementsEqual([Self.notes[0].id]))
    #expect(dropped.values.allSatisfy { $0.raw.hasPrefix("error:") })
    #expect(RequestHarness.sent(harness.send(.connected)) == [.event(Self.notes[1])])
  }

  @Test func eventsForARelayThatCannotBeReachedAreReported() {
    var harness = RequestHarness(connected: false)
    for note in Self.notes { harness.send(.publish(note)) }
    harness.send(.connectAttemptFailed)
    harness.send(.connectAttemptFailed)
    #expect(Set(Self.published(harness.send(.connectAttemptFailed)).keys) == Set(Self.notes.map(\.id)))
    #expect(!harness.machine.hasWork)
  }

  @Test func anEventTheRelayNeverAnswersIsReportedAndTheNextOneGoesOut() {
    var harness = RequestHarness()
    harness.send(.publish(Self.notes[0]))
    harness.send(.publish(Self.notes[1]))
    let late = harness.advance(to: .seconds(30))
    #expect(Self.published(late).keys.elementsEqual([Self.notes[0].id]))
    #expect(RequestHarness.sent(late) == [.event(Self.notes[1])])
    #expect(harness.receive(Self.ok(Self.notes[1])).contains(.cancel(.publishAnswer)))
  }

  /// Relays count what they refuse: whoever sent the event waits, and the connection sends nothing again by itself.
  @Test(arguments: ["rate-limited: slow down", "rate-limit: you note too much"])
  func aLimitIsReportedAtOnce(words: String) {
    var harness = RequestHarness()
    harness.send(.publish(Self.notes[0]))
    let refused = harness.receive(.ok(eventID: Self.notes[0].id, accepted: false, reason: RelayReason(words)))
    #expect(Self.published(refused) == [Self.notes[0].id: RelayReason(words)])
    #expect(RequestHarness.sent(harness.advance(to: .seconds(60))).isEmpty)
    #expect(RequestHarness.sent(harness.send(.publish(Self.notes[0]))) == [.event(Self.notes[0])])
  }

  /// A relay may want AUTH for writes alone: without it the event ends, and reads there go on.
  @Test func aWriteThatNeedsAuthDoesNotMakeTheRelayUnableToServeReads() {
    var session = SessionTests.session(signer: false)
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(.publish(Self.notes[0]), now: .zero)
    let refused = session.handle(
      .received(.ok(eventID: Self.notes[0].id, accepted: false, reason: RelayReason("auth-required: x"))), now: .zero)
    #expect(refused.contains { if case .published(_, false, _) = $0 { true } else { false } })
    #expect(!refused.contains { if case .routeCannotServe = $0 { true } else { false } })
    // A read it refuses makes it one.
    _ = session.handle(
      .submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [SessionTests.filter])), now: .zero)
    let read = session.handle(
      .received(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: x"))), now: .zero)
    #expect(read.contains { if case .routeCannotServe = $0 { true } else { false } })
  }
}
