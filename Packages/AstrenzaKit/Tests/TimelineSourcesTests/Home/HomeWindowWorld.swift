import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// A home store for the window's tests: one author's notes, one per second (or many in one second), signed by a
/// throwaway key, and a source opened on it as Home opens (`HomeStoreReads.restoringWindow`).
@MainActor
final class HomeWindowWorld {
  static let alice = TestSigner(label: "window-world-alice")
  var store = InMemoryStore()
  let authors: [PublicKey]
  /// The order checks of the sources this world opened or watches (`watch`).
  private var watches: [TimelineOrderWatch] = []

  init(authors: [PublicKey] = [HomeWindowWorld.alice.publicKey]) {
    self.authors = authors
  }

  /// Notes of `signer` at `seconds`, stored; returned newest first.
  @discardableResult
  func notes(_ seconds: some Sequence<Int64>, by signer: TestSigner = HomeWindowWorld.alice) -> [Event] {
    let events = seconds.map { Self.note(by: signer, at: $0, content: "note \($0)") }
    insert(events)
    return events.map(\.event).sorted { Self.order($0) < Self.order($1) }
  }

  /// `count` notes in one second, stored; returned in timeline order.
  func notes(count: Int, at second: Int64) -> [Event] {
    let events = (0..<count).map { Self.note(by: HomeWindowWorld.alice, at: second, content: "same second \($0)") }
    insert(events)
    return events.map(\.event).sorted { Self.order($0) < Self.order($1) }
  }

  func insert(_ events: [Event]) {
    insert(events.compactMap(VerifiedEvent.init(verifying:)))
  }

  func insert(_ events: [VerifiedEvent]) {
    _ = store.insert(events, from: nil)
  }

  /// Signing is deterministic (zero auxiliary randomness), so a note is signed and verified once for all the tests
  /// that build worlds of thousands of notes; without it they hold the main actor for minutes and other suites'
  /// time limits run out while they wait for it.
  private static var signed: [String: VerifiedEvent] = [:]

  private static func note(by signer: TestSigner, at second: Int64, content: String) -> VerifiedEvent {
    let key = "\(signer.label)|\(second)|\(content)"
    if let event = signed[key] { return event }
    guard let event = VerifiedEvent(verifying: signer.sign(createdAt: second, kind: 1, content: content)) else {
      preconditionFailure("a test signer's note verifies")
    }
    signed[key] = event
    return event
  }

  func deletion(of events: [Event], at second: Int64) -> Event {
    HomeWindowWorld.alice.sign(createdAt: second, kind: 5, tags: events.map { ["e", $0.id.hex] }, content: "")
  }

  static func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

  /// A source opened on the store with `saved` as the saved position, its first tick applied, its scan reads, span
  /// counts and unread range counts answered from the store at once (unless `answers` is false: the test answers them).
  func open(
    saved: HomeSavedPosition?, mutant: HomeTimelineMutant? = nil, answers: Bool = true
  ) throws -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: Set(authors), mutant: mutant)
    watch(source, mutant: mutant)
    let (window, restore) = try HomeStoreReads.restoringWindow(store, authors: authors, saved: saved)
    source.start(window)
    if let restore { source.restore(restore) }
    if answers { answer(source) }
    source.tick(now: 1)
    return source
  }

  /// Checks after every tick of `source` that its rows are in order (`TimelineOrderWatch`); a problem is an issue of
  /// the test unless it runs a mutant, and is among the `windowProblems` in any case.
  func watch(_ source: HomeTimelineSource, mutant: HomeTimelineMutant? = nil) {
    watches.append(TimelineOrderWatch(source, recordsIssues: mutant == nil))
  }

  /// The source's scan reads, span counts and unread range counts are read from the store when it asks.
  func answer(_ source: HomeTimelineSource) {
    source.scanLoadRequested = { [weak self, weak source] request in
      guard let self, let source else { return }
      do {
        source.scanLoaded(try HomeStoreReads.scan(self.store, authors: self.authors, request: request))
      } catch {
        source.scanFailed("\(error)")
      }
    }
    source.spanCountsRequested = { [weak self, weak source] request in
      guard let self, let source,
        let counts = try? HomeStoreReads.spanCounts(self.store, authors: self.authors, request: request)
      else { return }
      source.spanCounted(counts, for: request)
    }
    source.rangeCountRequested = { [weak self, weak source] request in
      guard let self, let source,
        let count = try? HomeStoreReads.rangeCount(self.store, authors: self.authors, request: request)
      else { return }
      source.rangeCounted(count, for: request)
    }
  }

  /// A batch the sync stored now, delivered to the source with its context, as the app delivers it.
  func deliver(_ events: [Event], to source: HomeTimelineSource) throws {
    let context = try HomeStoreReads.context(for: events, in: store) { source.materializer.profile($0) != nil }
    source.receive(events, context: context)
  }

  /// The stored notes and reposts of the authors their own authors did not delete.
  func homePosts() throws -> [HomeOrder] {
    let events = store.events(matching: Filter(authors: authors, kinds: [1, 6]))
    let deletions = store.events(matching: Filter(kinds: [5]))
    var deleted = Set<EventID>()
    for deletion in deletions {
      for tag in deletion.tags where tag.name == "e" {
        if let id = tag.value.flatMap(EventID.init(hex:)),
          events.contains(where: {
            $0.id == id && $0.pubkey == deletion.pubkey
          })
        {
          deleted.insert(id)
        }
      }
    }
    return events.filter { !deleted.contains($0.id) }.map(Self.order).sorted()
  }

  /// Every stored home post is in exactly one of: a row, a late insert waiting under R11, the span (counted, between
  /// the stretches) or the unloaded tail (below the lowest stretch); the span's count is a fresh count; the unread range
  /// lies below the read marker and its count, once asked for, is a fresh count; and the rows were in timeline order
  /// after every tick (`watch`) and are now. Returns the problems found.
  func windowProblems(_ source: HomeTimelineSource) throws -> [String] {
    var problems = watches.flatMap(\.problems)
    if let order = TimelineOrderWatch.problem(source) { problems.append("now: \(order)") }
    let shown = Set(source.rows.compactMap { source.order($0.id) })
    var waiting = Set<HomeOrder>()
    for change in source.changes.waitingLate {
      if case .insert(let id, _) = change.change, let post = source.materializer.post(id) { waiting.insert(post.order) }
    }
    let shape = source.materializer.shape
    let above = shape.span == nil ? nil : shape.top.lower
    let below = shape.lower?.upper
    let tailEdge = source.materializer.closed ? source.materializer.order.last : nil
    var spanCount = 0
    for post in try homePosts() {
      let inSpan = above.map { $0 < post } == true && below.map { post < $0 } == true
      let inTail = tailEdge.map { $0 < post } == true
      let places = [shown.contains(post), waiting.contains(post), inSpan, inTail].filter { $0 }.count
      if inSpan { spanCount += 1 }
      if places != 1 { problems.append("\(post.createdAt) is in \(places) places") }
    }
    if let total = shape.span?.total, total != min(spanCount, HomeStoreReads.countCap) {
      problems.append("the span counts \(total), the store holds \(spanCount) there")
    }
    if let range = source.unread.range {
      if let marker = source.unread.marker, range.upper < marker {
        problems.append("the unread range reaches above the read marker")
      }
      let inRange = try homePosts().filter(range.contains).count
      if !source.unread.rangeCountStale, source.unread.rangeCount != min(inRange, HomeStoreReads.countCap) {
        problems.append("the unread range counts \(source.unread.rangeCount), the store holds \(inRange) there")
      }
    }
    return problems
  }
}

extension HomeTimelineSource {
  /// Every post kept unread, the unread range's included wherever the reader is. The pill's `unreadCount` leaves the
  /// range out once it lies below the reader, so it cannot tell a post kept unread there from one that was lost.
  var keptUnread: Int { unread.unreadCount + spanUnreadCount + unread.rangeCount }
}
