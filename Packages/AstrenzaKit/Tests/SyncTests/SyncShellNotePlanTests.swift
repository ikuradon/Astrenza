import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// What the sync shell gives the by-id planner (decision 0002, "Resolvers", by-id reads): the relays `event_seen` lists
/// for the referencing event, the author's stored relay list, the home plan's relays for the author, the relays not to
/// ask, and the mobile data mode at the lookup's start. Each test names no relay in the hints that only that input
/// gives.
@Suite(.serialized, .hangCap)
struct SyncShellNotePlanTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests

  /// The relay that sent the referencing event holds the note: it is asked, and the note is found.
  @Test func theRelayThatSentTheReferencingEventIsAsked() async throws {
    let bed = try await Notes.world()
    let quote = Fix.authors[0].sign(createdAt: Fix.now - 100, kind: 1, content: "a quote")
    await bed.sync.writer.storeForTest([try #require(VerifiedEvent(verifying: quote))], from: Notes.hint)
    try #require(try bed.store.relays(seen: quote.id) == [Notes.hint])
    let result = await Notes.lookUp(hints: [Notes.target.postName: NoteHints(referencing: [quote.id])], in: bed)
    #expect(result == NoteLookupResult(found: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
  }

  /// The author's stored kind 10002 names the relay that holds the note.
  @Test func theAuthorsStoredRelayListIsAsked() async throws {
    let bed = try await Notes.world()
    try await QueryWorld.storeList(Fix.relayList(Notes.stranger, write: [Notes.hint]), in: bed)
    let result = await Notes.lookUp(
      hints: [Notes.target.postName: NoteHints(author: Notes.stranger.publicKey)], in: bed)
    #expect(result == NoteLookupResult(found: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
  }

  /// Author 2 has no relay list stored, and the home plan reads it from relay C (its NIP-05 relay), which holds a note
  /// older than the home window: relay C is asked, and the note is found.
  @Test func theHomePlansRelaysForTheAuthorAreAsked() async throws {
    let author = Fix.authors[2]
    let old = author.sign(createdAt: Fix.now - 50_000, kind: 1, content: "older than the window")
    let bed = try SyncWorld.make(notes: [2: [old]])
    await bed.discoverAndStart()
    try #require(await bed.sync.machine?.plan.relaysByAuthor[author.publicKey] == [Fix.relayC])
    try #require(try bed.store.event(id: old.id) == nil, "the home sync fetched the note")
    let result = await Notes.lookUp([old.postName], hints: [old.postName: NoteHints(author: author.publicKey)], in: bed)
    #expect(result == NoteLookupResult(found: [old.postName]))
    #expect(Notes.idRequests(bed, on: Fix.relayC) == 1)
  }

  /// Relay A asks for AUTH to read, so it cannot serve the read-only account: a hint naming it is never asked, and the
  /// note is asked on the next candidates.
  @Test func aRelayThatCannotServeTheAccountIsNeverAsked() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3, authOnA: true)
    await bed.discoverAndStart()
    try #require(await bed.sync.machine?.cannotServe[Fix.relayA] != nil, "relay A can serve the account")
    let before = Notes.idRequests(bed, on: Fix.relayA)
    let result = await Notes.lookUp(hints: [Notes.target.postName: NoteHints(explicit: [Fix.relayA.string])], in: bed)
    #expect(result == NoteLookupResult(notFound: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Fix.relayA) == before)
    #expect(Notes.idRequests(bed, on: Fix.own) == 1)
  }

  /// In mobile data mode the lookup has one wave: relays A and B (open sessions, two per note) are asked, and the own
  /// relay, open too, is left for a second wave that never comes.
  @Test func mobileDataModeAsksOneWave() async throws {
    let bed = try await Notes.world()
    await bed.sync.setMobileData(true)
    await bed.settle()
    try #require(Set(await bed.sync.sessions.keys) == [Fix.own, Fix.relayA, Fix.relayB])
    let hints = [Notes.target.postName: NoteHints(explicit: [Fix.relayA.string, Fix.relayB.string])]
    let result = await Notes.lookUp(hints: hints, in: bed)
    #expect(result == NoteLookupResult(notFound: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Fix.relayA) == 1)
    #expect(Notes.idRequests(bed, on: Fix.relayB) == 1)
    #expect(Notes.idRequests(bed, on: Fix.own) == 0, "a second wave asked the own relay")
  }
}
