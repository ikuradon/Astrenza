import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import TimelineSources

/// With no author to read, the home timeline reads no page: a timeline read with an empty author list would walk the
/// store's whole time index.
struct HomeStoreReadsEmptyAuthorsTests {
  /// Records the filter of every read but a read by id.
  private final class ReadLog {
    var filters: [Filter] = []
  }

  private struct LoggingStore: EventStore {
    var base: InMemoryStore
    let log: ReadLog

    mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult {
      base.insert(events, from: relay)
    }

    func events(matching filter: Filter) throws -> [Event] {
      log.filters.append(filter)
      return base.events(matching: filter)
    }

    func event(id: EventID) throws -> Event? { base.event(id: id) }

    func relays(seen id: EventID) throws -> Set<RelayURL> { base.relays(seen: id) }
  }

  @Test func noPageIsReadWithoutAuthors() throws {
    let alice = TestSigner(label: "empty-authors-alice")
    let saved = alice.sign(createdAt: 500, kind: 1, content: "saved")
    var base = InMemoryStore()
    _ = base.insert(
      [saved, alice.sign(createdAt: 600, kind: 1, content: "newer")].compactMap(VerifiedEvent.init(verifying:)),
      from: nil)
    let log = ReadLog()
    let store = LoggingStore(base: base, log: log)
    #expect(try HomeStoreReads.firstPage(store, authors: []).events.isEmpty)
    let through = HomeOrder(createdAt: saved.createdAt, id: saved.id)
    #expect(try HomeStoreReads.window(store, authors: [], around: through, marker: through).posts.isEmpty)
    let restoring = try HomeStoreReads.restoringWindow(
      store, authors: [], saved: HomeSavedPosition(post: saved.id, offset: 0))
    #expect(restoring.window.posts.isEmpty && restoring.restore?.order == through)
    let scan = HomeScanRequest(end: .newer, above: through, below: through, marker: nil)
    #expect(try HomeStoreReads.scan(store, authors: [], request: scan).page.isEmpty)
    let counts = HomeSpanCountRequest(above: through, below: through, marker: nil, number: 1)
    #expect(try HomeStoreReads.spanCounts(store, authors: [], request: counts).total == 0)
    #expect(log.filters.isEmpty)
    _ = try HomeStoreReads.firstPage(store, authors: [alice.publicKey])
    #expect(log.filters.first?.authors == [alice.publicKey])
  }
}
