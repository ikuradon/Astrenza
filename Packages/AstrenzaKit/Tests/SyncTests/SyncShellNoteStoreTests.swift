import AstrenzaCore
import FakeRelay
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Testing

@testable import Store
@testable import Sync

/// A by-id lookup on a store that fails (decision 0002, "Resolvers", by-id reads): not found means every relay asked
/// answered without the note, so a note the store did not write, or a lookup whose store reads failed, fails instead.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellNoteStoreTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests

  /// The hint relay sends the note and EOSE, but its write fails: the note failed, and the store does not hold it.
  @Test func aNoteTheStoreDidNotWriteFails() async throws {
    let bed = try await Notes.world()
    await bed.sync.writer.failWrites(of: [Notes.target.id])
    let result = await Notes.lookUp(in: bed)
    #expect(result == NoteLookupResult(failed: [Notes.target.id]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
    #expect(try bed.store.event(id: Notes.target.id) == nil)
    #expect(await bed.state.notes.contains { if case .storeFailed(Notes.hint, _, _) = $0 { true } else { false } })
  }

  /// Every relay asked answers without the note, but no read of the store's events works: the note failed.
  @Test func aNoteWhoseStoreReadFailsFails() async throws {
    let bed = try await Notes.world(start: false, onHint: [])
    try await bed.store.database.write { db in try db.execute(sql: "ALTER TABLE event RENAME TO event_unread") }
    #expect(throws: (any Error).self) { try bed.store.events(matching: Filter(ids: [Notes.target.id])) }
    let result = await Notes.lookUp(in: bed)
    #expect(result == NoteLookupResult(failed: [Notes.target.id]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
  }
}
