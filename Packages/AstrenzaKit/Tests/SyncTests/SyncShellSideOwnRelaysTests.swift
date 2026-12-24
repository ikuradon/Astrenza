import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// Timelines with posts of their own under "My relays only" (docs/spec.md, "Relays and data"). The person follows the
/// account's follow and the stranger, and names a relay of their own to read from.
@Suite(.serialized, .hangCap)
struct SyncShellSideOwnRelaysTests {
  typealias Fix = SyncFixtures
  typealias Own = SyncShellOwnRelaysTests

  static let person = SideWorld.person
  static let subject = TimelineSubject.home(of: person.publicKey)
  static let lists = [
    SideWorld.contactList([Own.follow, Own.stranger]),
    person.sign(createdAt: Fix.now - 4000, kind: 10_002, tags: [["r", Fix.relayC.string]], content: ""),
  ]

  /// Both find the posts the own read relays have, ask no other relay, and look for nobody's relays but the person's.
  @Test(arguments: [subject, .hashtag("nostr")])
  func itIsReadFromTheOwnRelaysAlone(_ subject: TimelineSubject) async throws {
    let there = Fix.notes(Own.stranger, count: 2) + [SideWorld.tagged(Fix.now - 100)]
    let elsewhere = [Own.stranger.sign(createdAt: Fix.now - 50, kind: 1, tags: [["t", "nostr"]], content: "elsewhere")]
    let bed = try Own.world(own: Self.lists + there)
    for relay in [Fix.bootA, Fix.relayA, Fix.relayC] { bed.network.store(Self.lists + elsewhere, on: relay) }
    await Own.start(bed)
    #expect(try there.allSatisfy { try bed.store.event(id: $0.id) == nil })

    let timeline = await bed.open(subject)
    let found = try bed.stored(subject.filter(authors: await timeline.authors() ?? []))
    #expect(found == Set((subject == Self.subject ? there.prefix(2) : there.suffix(1)).map(\.id)))
    let state = await bed.side
    #expect(state.discovery.phase == .finished && !state.discovery.missesFollowList && state.gaps.isEmpty)
    #expect(Own.opened(bed) == Own.readRelays)
    let requests = Own.requests(bed)
    #expect(Set(requests.keys) == Own.readRelays)
    let askedForLists = requests.values.joined().filter { $0.kinds?.contains(10_002) == true }
    let owners = Set(askedForLists.flatMap { $0.authors ?? [] })
    #expect(owners.isSubset(of: [Fix.account.publicKey, Self.person.publicKey]))
  }

  /// As without the setting: whom the person follows since the last time is missing down to where the list was, though
  /// each relay is judged for itself here.
  @Test func openedAgainItSaysWhatIsMissing() async throws {
    let bed = try Own.world(own: Self.lists)
    await Own.start(bed)
    await bed.open(Self.subject).close()
    let newer = SideWorld.contactList([Own.follow, Own.stranger, Fix.authors[2]], at: Fix.now)
    for relay in Own.readRelays { bed.network.store([newer], on: relay) }
    await bed.advance(by: .minutes(16))
    let depth = Fix.now - 3000
    _ = await bed.sync.openTimeline(Self.subject, shownDownTo: depth)
    await bed.settle()
    let state = await bed.side
    let start = try #require(await bed.sync.side?.machine?.windowStart)
    #expect(state.homeFloor == depth && depth < start)
    #expect(state.gaps == [depth...(start - 1)] && state.authorsWithGaps == 1)
  }
}
