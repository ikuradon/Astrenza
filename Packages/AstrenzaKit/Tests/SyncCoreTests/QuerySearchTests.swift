import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A search on relays (decision 0005, section 4): each named relay is asked once, its finds come in its order, and
/// nothing is recorded.
struct QuerySearchTests {
  typealias Fix = SyncFixtures

  static func spec(_ relays: [RelayURL]) -> QuerySpec {
    var spec = QuerySpec(authors: [], kinds: [1], search: "two words", recordsCoverage: false)
    spec.relays = relays
    return spec
  }

  static func found(_ driver: SyncDriver) -> [[EventID]] {
    driver.reports.compactMap { report in
      if case .queryFound(_, _, let events) = report { events.map(\.id) } else { nil }
    }
  }

  @Test func everyRelayIsAskedOnceAndItsOrderIsKept() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    QueryFixtures.start(&driver, 1, Self.spec([Fix.relayA, Fix.relayB]), lists: [])
    let asked = driver.submitted(.fetch)
    #expect(Set(asked.map(\.0)) == [Fix.relayA, Fix.relayB])
    #expect(asked.allSatisfy { $0.1.filters.allSatisfy { $0.search == "two words" && $0.kinds == [1] } })

    // The relay's own ranking: not by time. One of them could not be stored.
    let notes = Fix.notes(0, count: 3)
    let ranked = [notes[1], notes[2], notes[0]]
    let first = try #require(asked.first { $0.0 == Fix.relayB })
    driver.send(.events(Fix.relayB, first.1.id, ranked, unstored: [notes[2].id]))
    driver.send(.finished(Fix.relayB, first.1.id, RequestOutcome(ends: [.eose(hints: nil)])))
    #expect(Self.found(driver) == [[notes[1].id, notes[0].id]])
    #expect(QueryFixtures.ended(driver) == nil, "the other relay has not answered")

    // The other one answers a part and stays silent: that part counts, and the search says it is not whole.
    let second = try #require(asked.first { $0.0 == Fix.relayA })
    driver.send(.events(Fix.relayA, second.1.id, [notes[2]], unstored: []))
    let range = try #require(driver.machine.queries.ranges.keys.first)
    driver.send(.timer(.query(range)))
    #expect(Self.found(driver) == [[notes[1].id, notes[0].id], [notes[2].id]])
    #expect(
      QueryFixtures.ended(driver) == .partial([.unstored(Fix.relayB), .stopped(Fix.relayA, .timeLimit)]))
    #expect(driver.submitted(.fetch).count == 2, "no relay is asked for a second page")
    #expect(driver.recorded.isEmpty)
  }

  /// The account's own list first, then the relay entered on this device, then its read relays that say they search.
  /// A list that names only what no app may connect to is as good as none.
  @Test func theWordsGoToRelaysTheAccountChose() {
    func list(_ urls: [String]) -> Event {
      Fix.authors[0].sign(createdAt: 100, kind: 10_007, tags: urls.map { ["relay", $0] }, content: "")
    }
    let listed = RelayURL("wss://relay.example.com/one")
    func relays(_ list: Event?, device: RelayURL? = nil, searching: Set<RelayURL> = []) -> SearchRelays? {
      SearchRelays(list: list, device: device, readRelays: [Fix.relayA, Fix.relayB], searching: searching)
    }
    #expect(relays(list([listed.string]), device: Fix.relayC, searching: [Fix.relayB])?.relays == [listed])
    #expect(
      relays(list(["https://relay.example.com", "wss://relay.example.com:0"]), device: Fix.relayC)?.relays == [
        Fix.relayC
      ])
    #expect(relays(nil, device: Fix.relayC, searching: [Fix.relayB])?.source == .device)
    #expect(relays(nil, searching: [Fix.relayB, Fix.relayC])?.relays == [Fix.relayB])
    #expect(relays(nil) == nil, "the app names none of its own")
  }
  /// The words looked for in somebody's posts go first to where that person writes, when such a relay says that it
  /// searches; those for a timeline of certain relays to one of these, and to no other.
  @Test func theWordsForOneListGoToItsOwnRelays() {
    func relays(_ person: [RelayURL], searching: Set<RelayURL>) -> SearchRelays? {
      SearchRelays(
        list: nil, device: Fix.relayC, readRelays: [Fix.relayB], searching: searching, person: person)
    }
    let own = relays([Fix.relayA, Fix.relayB], searching: [Fix.relayB])
    #expect(own?.relays == [Fix.relayB] && own?.source == .person)
    #expect(relays([Fix.relayA], searching: [])?.source == .device)
    let timeline = SearchRelays(timelineOf: [Fix.relayA, Fix.relayB], searching: [Fix.relayB, Fix.relayC])
    #expect(timeline?.relays == [Fix.relayB] && timeline?.source == .timeline)
    #expect(SearchRelays(timelineOf: [Fix.relayA], searching: [Fix.relayC]) == nil)
  }
}
