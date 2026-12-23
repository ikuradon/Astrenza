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

  /// No more than was asked for: any post may answer a search, so a relay could fill the store with them.
  @Test func whatComesPastTheLimitIsDropped() {
    var harness = RequestHarness()
    let search = Filter(kinds: [1], limit: 2, search: "synthetic")
    let id = RequestHarness.reqIDs(harness.send(Machine.fetch("s", [search]))).first ?? ""
    let posts = (0..<4).map { Machine.author.sign(createdAt: 1_700_000_200 + $0, kind: 1, content: "synthetic") }
    let taken = posts.flatMap { Self.events(harness.receive(.event(subscriptionID: id, event: $0))) }
    #expect(taken == posts.prefix(2).map(\.id))
    #expect(!RequestHarness.finished(harness.receive(.eose(subscriptionID: id, hints: nil))).isEmpty)
  }

  /// A relay that does not search says nothing about the posts it serves, however it words that.
  @Test(arguments: ["unsupported: search", "restricted: this is a search-only relay"])
  func aRefusedSearchDoesNotStopOtherReads(reason: String) {
    var harness = RequestHarness()
    for round in 1...LearnedLimits.refusedShapeThreshold {
      harness.send(Machine.fetch("s\(round)", [Self.search]))
      let id = RequestHarness.reqIDs(harness.commands).last ?? ""
      harness.receive(.closed(subscriptionID: id, reason: RelayReason(reason)))
    }
    #expect(RequestHarness.reqIDs(harness.send(Machine.fetch("notes", [Filter(kinds: [1], limit: 20)]))).count == 1)
  }

  /// A relay may want AUTH for searches alone. Without a signer, or after the user's no, the search ends, and the relay
  /// goes on being read; a read it refuses makes it one that cannot serve the account.
  @Test(arguments: [false, true])
  func aSearchThatNeedsAuthDoesNotMakeTheRelayUnableToServeReads(signer: Bool) {
    var session = SessionTests.session(own: false, signer: signer)
    var output: [SessionCommand] = []
    /// Asks, has the relay want AUTH for it, and says no when the user is asked.
    func refuse(_ name: String, _ filter: Filter, as subscription: String) -> [SessionCommand] {
      _ = session.handle(
        .submit(RequestSpec(id: RequestID(name), mode: .fetch, filters: [filter])), now: .zero)
      var output = session.handle(
        .received(.closed(subscriptionID: subscription, reason: RelayReason("auth-required: x"))), now: .zero)
      for case .askUserForAuth(let question) in output {
        #expect(session.readsWaitForAnswer == (filter.search == nil), "other reads would wait for the search")
        output += session.handle(.authAnswer(question, .deny), now: .zero)
      }
      return output
    }
    func cannotServe(_ output: [SessionCommand]) -> Bool {
      output.contains { if case .routeCannotServe = $0 { true } else { false } }
    }
    func ended(_ output: [SessionCommand], _ name: String) -> Bool {
      output.contains { if case .finished(RequestID(name), _) = $0 { true } else { false } }
    }
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    output = refuse("search", Self.search, as: "rc-f1")
    #expect(ended(output, "search") && !cannotServe(output))
    output = refuse("read", SessionTests.filter, as: "rc-f2")
    #expect(ended(output, "read") && cannotServe(output))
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
