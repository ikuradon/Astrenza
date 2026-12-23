import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// A NIP-50 search on one relay: what it may answer, and what its refusal says about other requests.
struct SearchRequestTests {
  typealias Machine = RequestMachineTests
  static let search = Filter(kinds: [1], limit: 20, search: "synthetic")

  private static func events(_ commands: [RequestCommand]) -> [EventID] {
    commands.compactMap { if case .event(_, let event) = $0 { event.id } else { nil } }
  }

  /// The words go out with it, and the relay may answer with any post of the kind asked, not with another kind.
  @Test func theRelayAnswersWithPostsOfTheKindAsked() {
    var harness = RequestHarness()
    let sent = RequestHarness.sent(harness.send(Machine.fetch("s", [Self.search])))
    guard case .req(let id, let filters)? = sent.first else {
      Issue.record("nothing was sent")
      return
    }
    #expect(filters == [Self.search])
    #expect(Self.events(harness.receive(.event(subscriptionID: id, event: Machine.note))) == [Machine.note.id])
    let reaction = Machine.author.sign(createdAt: 1_700_000_100, kind: 7, content: "+")
    #expect(Self.events(harness.receive(.event(subscriptionID: id, event: reaction))).isEmpty)
  }

  /// A relay that does not search says nothing about the posts it serves.
  @Test func aRefusedSearchDoesNotStopOtherReads() {
    var harness = RequestHarness()
    for round in 1...LearnedLimits.refusedShapeThreshold {
      harness.send(Machine.fetch("s\(round)", [Self.search]))
      let id = RequestHarness.reqIDs(harness.commands).last ?? ""
      harness.receive(.closed(subscriptionID: id, reason: RelayReason("unsupported: search")))
    }
    #expect(RequestHarness.reqIDs(harness.send(Machine.fetch("notes", [Filter(kinds: [1], limit: 20)]))).count == 1)
  }

  /// A relay that only searches is asked for searches and nothing else.
  @Test func aSearchOnlyRelayIsAskedForSearches() {
    var harness = RequestHarness()
    harness.send(Machine.fetch("notes"))
    let id = RequestHarness.reqIDs(harness.commands).last ?? ""
    harness.receive(.closed(subscriptionID: id, reason: RelayReason("restricted: this is a search-only relay")))
    #expect(RequestHarness.reqIDs(harness.send(Machine.fetch("again"))).isEmpty)
    #expect(RequestHarness.reqIDs(harness.send(Machine.fetch("s", [Self.search]))).count == 1)
  }
}
