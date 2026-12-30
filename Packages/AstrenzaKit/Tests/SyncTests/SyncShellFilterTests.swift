import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A timeline read from relays the user names, or by a filter of their own (docs/spec.md, "Timelines").
@Suite(.serialized, .hangCap)
struct SyncShellFilterTests {
  typealias Fix = SyncFixtures
  typealias World = SideWorld
  typealias Own = SyncShellOwnRelaysTests

  private static func post(_ second: Int64, kind: Int = 1) -> Event {
    World.stranger.sign(createdAt: second, kind: kind, content: "post \(second)")
  }

  /// The relay is asked for everybody's posts and what deletes them, and no other relay is. What it sends that is in the
  /// store already, since Home has it from elsewhere, belongs to the timeline all the same.
  @Test func aRelaysTimelineIsReadFromThatRelayAlone() async throws {
    let there = [Self.post(Fix.now - 100), Self.post(Fix.now - 200, kind: 6)]
    let bed = try World.make(notes: [Fix.relayC: there, Fix.own: [Self.post(Fix.now - 150)]])
    await bed.discoverAndStart()
    let subject = TimelineSubject.filter(try #require(PostFilter(relays: [Fix.relayC])))
    var batches = await bed.sync.storedEventsCountingMarks(seenOn: subject.seenOn).events.makeAsyncIterator()
    let timeline = await bed.open(subject)
    #expect(try bed.stored(Filter(authors: [World.stranger.publicKey])) == Set(there.map(\.id)))
    #expect(bed.asked(Fix.relayC).joined().allSatisfy { $0.authors == nil && $0.kinds == [1, 5, 6] })
    #expect(await bed.side.gaps.isEmpty)
    #expect(await timeline.authors() == nil)

    let homes = Fix.authors[0].sign(createdAt: Fix.now, kind: 1, content: "Home's")
    await bed.publish(homes, on: Fix.relayA)
    await bed.publish(homes, on: Fix.relayC)
    var told = 0
    while told < 2, let batch = await batches.next() { told += batch.count { $0.id == homes.id } }
    #expect(try bed.store.relays(seen: homes.id) == [Fix.relayA, Fix.relayC])
    await timeline.close()
    await bed.advancePastIdle()
    #expect(await bed.sync.sessions[Fix.relayC] == nil)
  }

  /// A filter without relays is asked of the account's read relays, as a hashtag is.
  @Test func aFilterIsAskedOfTheReadRelays() async throws {
    let me = Fix.account.publicKey
    let named = World.stranger.sign(createdAt: Fix.now - 60, kind: 1, tags: [["p", me.hex]], content: "for you")
    let bed = try World.make(notes: [Fix.own: [named, Self.post(Fix.now - 50)], Fix.relayC: [Self.post(Fix.now - 40)]])
    await bed.discoverAndStart()
    let filter = try #require(PostFilter(posts: Filter(kinds: [1], tagValues: ["p": [me.hex]])))
    _ = await bed.open(.filter(filter))
    #expect(try bed.stored(Filter(authors: [World.stranger.publicKey])) == [named.id])
    #expect(await bed.side.plan?.relays == [Fix.own])
  }

  /// "My relays only": a relay that is not the account's is not asked, whatever the timeline names, and it is named.
  @Test func withMyRelaysOnlyAnotherRelayIsLeftOut() async throws {
    let bed = try Own.world(own: [Self.post(Fix.now - 100)])
    await Own.start(bed)
    _ = await bed.open(.filter(try #require(PostFilter(relays: [Fix.relayC, Own.second]))))
    #expect(Own.opened(bed) == Own.readRelays)
    let state = await bed.side
    #expect(state.leftOut == [Fix.relayC: .notOwn] && state.plan?.relays == [Own.second])
  }
}
