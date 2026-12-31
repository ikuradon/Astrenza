import AstrenzaCore
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// A comparison with a relay as one request (NIP-77): what is known does not come again, and what the relay says is
/// bounded.
struct RequestComparisonTests {
  static let author = TestSigner(label: "relaycore-comparison")
  static let notes = (0..<8).map { author.sign(createdAt: 1_700_000_000 + Int64($0), kind: 1, content: "note \($0)") }
  static let filter = Filter(authors: [author.publicKey], kinds: [1])
  static let id = "rc-n1"

  static func items(_ events: [Event]) -> [Negentropy.Item] { events.map { .init(createdAt: $0.createdAt, id: $0.id) } }

  /// The first three notes are known here. The relay has these, and answers.
  static func compare(with relay: [Negentropy.Item], maxLimit: Int? = nil) throws -> (RequestHarness, [RequestCommand])
  {
    var information = RelayInformation(maxLimit: maxLimit)
    information.compares = true
    var harness = RequestHarness(information: information)
    var spec = RequestSpec(id: RequestID("look"), mode: .fetch, operation: .compare, filters: [filter])
    spec.known = items(Array(notes[..<3]))
    let sent = RequestHarness.sent(harness.send(.submit(spec)))
    guard case .negOpen(Self.id, filter, let first)? = sent.first, let opening = Hex.decode(first) else {
      Issue.record("nothing was opened: \(sent)")
      return (harness, [])
    }
    let reply = try #require(Negentropy(relay).answer(opening, isAnswering: true).reply)
    let output = harness.receive(.negMsg(subscriptionID: id, message: Hex.encode(reply)))
    return (harness, output)
  }

  static func ask(_ events: [Event]) -> ClientMessage {
    let ids = events.map(\.id).sorted()
    return .req(subscriptionID: id, filters: [Filter(ids: ids, kinds: [1], limit: ids.count)])
  }

  @Test func whatIsMissingIsAskedForByItsIdInPages() throws {
    let missing = Self.notes[3...].sorted { $0.id < $1.id }
    var (harness, output) = try Self.compare(with: Self.items(Array(Self.notes[1...])), maxLimit: 3)
    #expect(RequestHarness.sent(output) == [.negClose(subscriptionID: Self.id), Self.ask(Array(missing[..<3]))])
    // Neither what was not asked for nor a second copy counts, or is passed on.
    let isPassedOn = [Self.notes[0], missing[4], missing[0], missing[0], missing[1]].map { event in
      harness.receive(.event(subscriptionID: Self.id, event: event)).contains {
        if case .event = $0 { true } else { false }
      }
    }
    #expect(isPassedOn == [false, false, true, false, true])
    output = harness.receive(.eose(subscriptionID: Self.id, hints: nil))
    #expect(RequestHarness.sent(output) == [.close(subscriptionID: Self.id), Self.ask(Array(missing[3...]))])
    for event in missing[3...] { harness.receive(.event(subscriptionID: Self.id, event: event)) }
    output = harness.receive(.eose(subscriptionID: Self.id, hints: nil))
    #expect(RequestHarness.sent(output) == [.close(subscriptionID: Self.id)])
    let held = Self.notes[1..<3].map(\.id)
    #expect(
      RequestHarness.finished(output)[RequestID("look")]?.ends == [.compared(held: held, rest: Self.notes[1].createdAt)]
    )
    #expect(harness.machine.activeCount == 0)
  }

  /// The slot is free again after each of these, and whoever asked hears of a refusal.
  @Test func aRelayThatLiesOrGivesUpEndsIt() throws {
    let id = RequestID("look")
    func isRefused(_ output: [RequestCommand], _ harness: RequestHarness) -> Bool {
      guard case .refused? = RequestHarness.finished(output)[id]?.ends.first else { return false }
      return harness.machine.activeCount == 0
    }
    // It named two and sends none.
    var (harness, output) = try Self.compare(with: Self.items(Array(Self.notes[..<5])))
    output = harness.receive(.eose(subscriptionID: Self.id, hints: nil))
    #expect(isRefused(output, harness))
    // It names more than anybody writes in a day.
    let many = (0...Comparison.mostMissing).compactMap { index -> Negentropy.Item? in
      let digits = String(index)
      let id = EventID(hex: String(repeating: "b", count: 64 - digits.utf8.count) + digits)
      return id.map { Negentropy.Item(createdAt: 1_700_000_000, id: $0) }
    }
    (harness, output) = try Self.compare(with: many)
    #expect(isRefused(output, harness))
    #expect(RequestHarness.sent(output) == [.negClose(subscriptionID: Self.id)])
    // It refuses in the middle: that is no word against its REQs.
    (harness, _) = try Self.compare(with: Self.items(Self.notes))
    output = harness.receive(.negErr(subscriptionID: Self.id, reason: RelayReason("blocked: too much")))
    #expect(RequestHarness.finished(output)[id]?.ends == [.closed(RelayReason("blocked: too much"))])
    #expect(harness.machine.learned == LearnedLimits() && harness.machine.activeCount == 0)
  }
}
