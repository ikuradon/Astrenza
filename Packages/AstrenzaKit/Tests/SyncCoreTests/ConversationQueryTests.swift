import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// What a conversation needs of a query beside the relays of the people it is written to: the relays of the others in it
/// (`QuerySpec.others`), hints, and where a relay stopped (`QueryPartialReason.cut`).
struct ConversationQueryTests {
  private typealias Fix = SyncFixtures
  private typealias Query = QueryFixtures
  private static let people = (0..<6).map { TestSigner(label: "conversation-query-\($0)") }

  private static func reads(_ person: Int, _ relays: [RelayURL]) -> Event {
    people[person].sign(
      createdAt: 1_000, kind: 10_002, tags: relays.map { ["r", $0.string, "read"] }, content: "")
  }

  private static func relay(_ name: String) -> RelayURL { RelayURL("wss://\(name).conversation.example.com") }

  /// The relays most of the others read come first, four of them at most, then two of the hints that name a public
  /// host. None with only the own relays, and none on mobile data.
  @Test func theRelaysMostOfTheOthersReadAreAskedBesideThePlannedOnes() {
    let own = Self.relay("own")
    let shared = Self.relay("shared")
    var input = QueryPlanner.Input(
      authors: [],
      lists: (0..<6).map { Self.reads($0, $0 < 3 ? [Self.relay("p\($0)"), shared, own] : [Self.relay("p\($0)")]) },
      ownReadRelays: [own])
    input.others = Self.people.map(\.publicKey)
    input.hints = [
      RelayURL("ws://" + "192.168.1.2"), own, Self.relay("seen"), Self.relay("named"), Self.relay("third"),
    ]
    let planned = QueryPlanner.plan(input).map(\.relay)
    #expect(planned == [own])
    let extras = QueryPlanner.extras(input, beside: planned)
    #expect(extras.first == shared)
    #expect(extras.count == QueryPlanner.otherRelayLimit + QueryPlanner.hintRelayLimit)
    #expect(Array(extras.suffix(2)) == [Self.relay("seen"), Self.relay("named")])
    input.mobileData = true
    #expect(QueryPlanner.extras(input, beside: planned).isEmpty)
    (input.mobileData, input.mode) = (false, .ownRelays)
    #expect(QueryPlanner.extras(input, beside: planned).isEmpty)
  }

  private static let post = Query.alice.sign(createdAt: Fix.now - 50_000, kind: 1, content: "a post")

  private static func replies(_ count: Int) -> [Event] {
    (0..<count).map {
      people[0].sign(
        createdAt: Fix.now - 10 - Int64($0) * 30, kind: 1, tags: [["e", post.id.hex, "", "root"]], content: "\($0)")
    }
  }

  private static func spec(pages: Int) -> QuerySpec {
    var spec = QuerySpec(
      authors: [], kinds: [1, 5], tags: ["e": [post.id.hex]], pages: pages, recordsCoverage: false)
    spec.recipients = [people[1].publicKey]
    return spec
  }

  /// A relay that runs out of pages says from where to go on, and going on there finds the rest.
  @Test func aCutQuestionGoesOnWhereTheRelayStopped() throws {
    var driver = Query.driver(notes: 0)
    let replies = Self.replies(130)
    driver.relayEvents[Fix.relayA] = replies
    var spec = Self.spec(pages: 2)
    var number = 1
    Query.start(&driver, number, spec, lists: [Self.reads(1, [Fix.relayA])])
    while case .partial(let reasons) = Query.ended(driver, number), number < 5 {
      guard case .cut(let relay, let second) = try #require(reasons.first) else {
        Issue.record("stopped for \(reasons)")
        return
      }
      #expect(relay == Fix.relayA && second < spec.until ?? .max)
      (spec.recipients, spec.relays, spec.until) = ([], [relay], second)
      number += 1
      Query.start(&driver, number, spec)
    }
    #expect(Query.ended(driver, number) == .complete)
    #expect(replies.allSatisfy { driver.stored.contains($0.id) })
  }

  /// A relay asked on the side that has more than it sent says so, like the others.
  @Test func aRelayOnTheSideSaysWhereItStopped() throws {
    var driver = Query.driver(notes: 0)
    driver.relayEvents[Fix.relayB] = Self.replies(130)
    var spec = Self.spec(pages: 2)
    spec.hints = [Fix.relayB]
    Query.start(&driver, 1, spec, lists: [Self.reads(1, [Fix.relayA])])
    guard case .partial(let reasons) = Query.ended(driver, 1), case .cut(let relay, _) = try #require(reasons.first)
    else {
      Issue.record("nothing says that there is more")
      return
    }
    #expect(relay == Fix.relayB && reasons.count == 1)
  }

  /// A relay asked on the side that does not answer leaves the question complete; one of the planned ones does not.
  @Test func onlyThePlannedRelaysCountAsSilent() {
    for isPlanned in [true, false] {
      var driver = Query.driver(notes: 0)
      driver.autoAnswer = false
      var spec = Self.spec(pages: 2)
      spec.recipients = isPlanned ? [Self.people[1].publicKey] : []
      spec.others = isPlanned ? [] : [Self.people[1].publicKey]
      spec.hints = [Fix.relayB]
      Query.start(&driver, 1, spec, lists: [Self.reads(1, [Fix.relayA])])
      driver.send(.routeCannotServe(Fix.relayA, reason: "paid"))
      driver.send(.routeCannotServe(Fix.relayB, reason: "paid"))
      let reasons = if case .partial(let reasons) = Query.ended(driver) { reasons } else { [QueryPartialReason]() }
      #expect(reasons.contains(.stopped(Fix.relayA, .cannotServe)) == isPlanned)
      #expect(!reasons.contains(.stopped(Fix.relayB, .cannotServe)))
    }
  }
}
