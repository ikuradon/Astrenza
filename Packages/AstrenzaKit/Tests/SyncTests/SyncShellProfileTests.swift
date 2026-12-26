import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The resolvers' kind 0 lookups on the sync shell (decision 0002, "Resolvers"): they ask the open sessions, store what
/// they find like every event, and end however the relays answer.
@Suite(.serialized, .hangCap)
struct SyncShellProfileTests {
  typealias Fix = SyncFixtures

  @Test func aLookupStoresTheProfileItFindsOnTheAuthorsRoute() async throws {
    let profile = Fix.authors[0].sign(createdAt: Fix.now - 100, kind: 0, content: #"{"name":"author zero"}"#)
    let bed = try SyncWorld.make(notes: [0: [profile]])
    await bed.discoverAndStart()
    let stream = await bed.sync.storedEvents()
    let lookup = Task { await bed.sync.lookUpProfiles([Fix.authors[0].publicKey]) }
    #expect(await spin(until: { await !bed.sync.profileLookups.running.isEmpty }))
    await bed.settle()
    let found = await lookup.value
    #expect(found == ProfileLookupResult(found: [Fix.authors[0].publicKey]))
    #expect(try bed.store.events(matching: Filter(ids: [profile.id], kinds: [0])).map(\.id) == [profile.id])
    var delivered: [EventID] = []
    for await batch in stream {
      delivered += batch.map(\.id)
      if delivered.contains(profile.id) { break }
    }
  }

  /// A stored kind 0 that is no profile gives the rows nothing, so the author is not found: found authors are not asked
  /// for again soon, and the rows would ask again at every window. The relay did answer.
  @Test func aKindZeroThatIsNoProfileIsNotFound() async throws {
    let profile = Fix.authors[0].sign(createdAt: Fix.now - 100, kind: 0, content: "not a profile")
    let bed = try SyncWorld.make(notes: [0: [profile]])
    await bed.discoverAndStart()
    let lookup = Task { await bed.sync.lookUpProfiles([Fix.authors[0].publicKey]) }
    #expect(await spin(until: { await !bed.sync.profileLookups.running.isEmpty }))
    await bed.settle()
    #expect(await lookup.value == ProfileLookupResult(notFound: [Fix.authors[0].publicKey]))
    #expect(try bed.store.events(matching: Filter(ids: [profile.id], kinds: [0])).map(\.id) == [profile.id])
  }

  /// On a one-slot relay the live stream holds the slot, and a lookup waits behind it until the deadline cancels it.
  /// Nobody answered: that says nothing of the profile.
  @Test func aLookupWaitingForTheSlotOfAOneSlotRelayEndsAtItsDeadline() async throws {
    let bed = try SyncWorld.make()
    bed.fetcher.set(RelayInformationDocument(maxSubscriptions: 1), for: Fix.relayA)
    await bed.discoverAndStart()
    #expect(await bed.state.relays[Fix.relayA]?.liveSince != nil, "no live stream holds relay A's slot")
    let ended = Task { await bed.sync.lookUpProfiles([Fix.authors[0].publicKey]) }
    #expect(await spin(until: { await !bed.sync.profileLookups.running.isEmpty }))
    await bed.settle()
    await bed.advance(by: .seconds(14))
    #expect(await bed.sync.profileLookups.running.count == 1, "the lookup ended before its deadline")
    await bed.advance(by: .seconds(1))
    // Without the deadline the lookup would wait for good: fail on that instead of waiting with it.
    guard await spin(until: { await bed.sync.profileLookups.running.isEmpty }) else {
      Issue.record("the lookup did not end at its deadline")
      return
    }
    #expect(await ended.value == ProfileLookupResult())
  }

  @Test func aLookupEndsWhenTheSyncStops() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3, neverAnswer: true)
    await bed.discoverAndStart()
    let ended = Task { await bed.sync.lookUpProfiles([Fix.authors[0].publicKey]) }
    #expect(await spin(until: { await !bed.sync.profileLookups.running.isEmpty }))
    await bed.sync.stop()
    #expect(await ended.value == ProfileLookupResult())
    #expect(await bed.sync.lookUpProfiles([Fix.authors[0].publicKey]) == ProfileLookupResult())
  }

  /// A profile stored before is there, but nobody said that it is still the newest.
  @Test func withNoSessionOpenALookupReturnsAtOnce() async throws {
    let bed = try SyncWorld.make()
    #expect(await bed.sync.lookUpProfiles([Fix.authors[0].publicKey]) == ProfileLookupResult())
    let stored = Fix.authors[1].sign(createdAt: Fix.now - 100, kind: 0, content: #"{"name":"author one"}"#)
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: stored))], from: nil)
    let known: Set = [Fix.authors[1].publicKey]
    #expect(await bed.sync.lookUpProfiles(Array(known)) == ProfileLookupResult(found: known, answered: []))
    #expect(await bed.sync.profileLookups.running.isEmpty)
  }
}
