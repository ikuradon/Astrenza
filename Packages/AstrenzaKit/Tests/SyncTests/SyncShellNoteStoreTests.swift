import AstrenzaCore
import FakeRelay
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Store
@testable import Sync

/// A by-id lookup on a store that fails (decision 0002, "Resolvers", by-id reads): not found means every relay asked
/// answered without the note, so a note the store did not write, or a lookup whose store reads failed, fails instead.
@Suite(.serialized, .hangCap)
struct SyncShellNoteStoreTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests

  /// The hint relay sends the note and EOSE, but its write fails: the note failed, and the store does not hold it.
  @Test func aNoteTheStoreDidNotWriteFails() async throws {
    let bed = try await Notes.world()
    await bed.sync.writer.failWrites(of: [Notes.target.id])
    let result = await Notes.lookUp(in: bed)
    #expect(result == NoteLookupResult(failed: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
    #expect(try bed.store.event(id: Notes.target.id) == nil)
    #expect(await bed.state.notes.contains { if case .storeFailed(Notes.hint, _, _) = $0 { true } else { false } })
  }

  /// Every relay asked answers without the note, and only the reads before each wave and at the lookup's end fail:
  /// which notes the store holds is not known there, so the note failed.
  @Test func aNoteWhoseWaveReadFailsFails() async throws {
    let bed = try await Notes.world(start: false, onHint: [])
    let table = await Self.failReads(.wave, in: bed)
    let result = await Notes.lookUp(in: bed)
    try #require(table.breaks > 0, "no wave read failed")
    #expect(!table.broken, "the last read failed")
    #expect(result == NoteLookupResult(failed: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
  }

  /// Every relay asked answers without the note, and only the caller's last read fails: the note failed.
  @Test func aNoteWhoseLastReadFailsFails() async throws {
    let bed = try await Notes.world(start: false, onHint: [])
    let table = await Self.failReads(.end, in: bed)
    let result = await Notes.lookUp(in: bed)
    try #require(table.broken && table.breaks == 1, "the last read did not fail, or another did")
    #expect(result == NoteLookupResult(failed: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
  }

  /// Breaks the store's event table for each read of a lookup's notes of that kind, and mends it for every other.
  static func failReads(_ failing: NoteRead, in bed: SyncTestBed) async -> BrokenTable {
    let table = BrokenTable()
    let database = bed.store.database
    await bed.sync.watchNoteReads { read in
      let broken = table.broken
      guard (read == failing) != broken else { return }
      let rename = broken ? "event_unread RENAME TO event" : "event RENAME TO event_unread"
      do {
        try database.write { db in try db.execute(sql: "ALTER TABLE \(rename)") }
        table.set(broken: !broken)
      } catch {
        Issue.record(error, "the event table was not renamed")
      }
    }
    return table
  }

  /// Every relay asked answers without the note, but no read of the store's events works: the note failed.
  @Test func aNoteWhoseStoreReadFailsFails() async throws {
    let bed = try await Notes.world(start: false, onHint: [])
    try await bed.store.database.write { db in try db.execute(sql: "ALTER TABLE event RENAME TO event_unread") }
    #expect(throws: (any Error).self) { try bed.store.events(matching: Filter(ids: [Notes.target.id])) }
    let result = await Notes.lookUp(in: bed)
    #expect(result == NoteLookupResult(failed: [Notes.target.postName]))
    #expect(Notes.idRequests(bed, on: Notes.hint) == 1)
  }
}

/// Whether a test broke the store's event table now, and how often it did.
final class BrokenTable: Sendable {
  private let state = Mutex((broken: false, breaks: 0))

  var broken: Bool { state.withLock { $0.broken } }
  var breaks: Int { state.withLock { $0.breaks } }

  func set(broken: Bool) {
    state.withLock {
      $0.broken = broken
      if broken { $0.breaks += 1 }
    }
  }
}
