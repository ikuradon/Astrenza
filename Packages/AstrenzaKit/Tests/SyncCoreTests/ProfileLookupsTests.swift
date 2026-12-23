import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// The resolvers' kind 0 lookups (decision 0002, "Resolvers"): routes first, open sessions only, never an index relay.
struct ProfileLookupsTests {
  static let authors = (0..<3).map { TestSigner(label: "profile-lookup-\($0)").publicKey }
  static let relayA = RelayURL("wss://relay-a.example.com")
  static let relayB = RelayURL("wss://relay-b.example.com")
  static let relayC = RelayURL("wss://relay-c.example.com")
  static let own = RelayURL("wss://own.example.com")

  static var plan: OutboxPlan {
    var plan = OutboxPlan()
    plan.relaysByAuthor = [
      authors[0]: [relayB, relayA, relayC],
      authors[1]: [BootstrapRelays.indexes[0], relayC],
    ]
    return plan
  }

  @Test func anAuthorIsAskedOnItsOpenRouteRelaysElseOnTheOwnReadRelays() {
    let open: Set = [Self.relayA, Self.relayB, Self.relayC, Self.own, BootstrapRelays.indexes[0]]
    let assignment = ProfileLookups.assign(
      Self.authors, plan: Self.plan, ownReadRelays: [Self.own, BootstrapRelays.indexes[0]], open: open)
    let expected: [(RelayURL, [PublicKey])] = [
      (Self.own, [Self.authors[2]]),
      (Self.relayA, [Self.authors[0]]),
      (Self.relayB, [Self.authors[0]]),
      (Self.relayC, [Self.authors[1]]),
    ].sorted { $0.0 < $1.0 }.map { ($0.0, $0.1.sorted()) }
    #expect(assignment.map(\.relay) == expected.map(\.0))
    #expect(assignment.map(\.authors) == expected.map(\.1))
  }

  @Test func noSessionOpensForALookup() {
    let assignment = ProfileLookups.assign(
      Self.authors, plan: Self.plan, ownReadRelays: [Self.own], open: [Self.relayC])
    #expect(assignment.map(\.relay) == [Self.relayC])
    #expect(assignment.first?.authors == [Self.authors[0], Self.authors[1]].sorted())
  }

  @Test func aLookupEndsWhenEveryRequestEnded() throws {
    var lookups = ProfileLookups()
    let (lookup, requests) = lookups.start([(Self.relayA, [Self.authors[0]]), (Self.relayB, Self.authors)])
    #expect(requests.count == 2)
    let filter = try #require(requests.last?.spec.filters.first)
    #expect(filter.kinds == [0])
    #expect(filter.limit == Self.authors.count)
    #expect(requests.allSatisfy { ProfileLookups.isLookup($0.spec.id) })
    #expect(lookups.finished(requests[0].spec.id) == nil)
    #expect(lookups.isRunning(lookup))
    #expect(lookups.finished(requests[1].spec.id) == lookup)
    #expect(!lookups.isRunning(lookup))
    #expect(lookups.finished(requests[1].spec.id) == nil)
  }

  /// One relay answers, the other refuses or stays silent: only who the first was asked for counts as answered.
  @Test func theAuthorsARelayAnsweredAboutAreKnown() {
    var lookups = ProfileLookups()
    let (lookup, requests) = lookups.start([(Self.relayA, [Self.authors[0]]), (Self.relayB, Self.authors)])
    _ = lookups.finished(requests[0].spec.id, answered: true)
    _ = lookups.finished(requests[1].spec.id)
    #expect(lookups.takeAnswered(lookup) == [Self.authors[0]])
    let (late, asked) = lookups.start([(Self.relayA, [Self.authors[1]]), (Self.relayB, [Self.authors[0]])])
    _ = lookups.finished(asked[0].spec.id, answered: true)
    _ = lookups.expire(late)
    #expect(lookups.takeAnswered(late) == [Self.authors[1]])
    #expect(lookups.takeAnswered(late).isEmpty)
  }

  @Test func aLookupWithNoRelayEndsAtOnce() {
    var lookups = ProfileLookups()
    let (lookup, requests) = lookups.start([])
    #expect(requests.isEmpty)
    #expect(!lookups.isRunning(lookup))
  }

  @Test func theDeadlineEndsALookupAndNamesTheRequestsToCancel() {
    var lookups = ProfileLookups()
    let (lookup, requests) = lookups.start([(Self.relayA, [Self.authors[0]]), (Self.relayB, [Self.authors[1]])])
    _ = lookups.finished(requests[0].spec.id)
    let cancelled = lookups.expire(lookup)
    #expect(cancelled.map(\.relay) == [Self.relayB])
    #expect(cancelled.map(\.id) == [requests[1].spec.id])
    #expect(!lookups.isRunning(lookup))
    // A late end of a cancelled request ends nothing.
    #expect(lookups.finished(requests[1].spec.id) == nil)
    #expect(lookups.expire(lookup).isEmpty)
  }
}
