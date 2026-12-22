import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// The list the scan row's cases run on.
extension ScanRowTests {
  /// A window of 20 newest posts, a span of `span` posts and 60 posts around the saved one, 100 s apart, by alice and
  /// bob, of several heights; the scan row's reads answered from those posts at once, or, with `holdsReads`, when the test
  /// answers them (`answerHeldReads()`). `saved`: a relaunch at that post of the 60 (newest first), the newest post read
  /// too, so every post above it is unread.
  @MainActor
  final class Window {
    let posts: [Event]
    let newest: [Event]
    let around: [Event]
    let source: HomeTimelineSource
    let sim: ContainerSimulation
    /// The posts the scan reads brought.
    private(set) var loaded: [TimelineRowID] = []
    /// The reads the source asked for and the test has not answered yet (`holdsReads`).
    private(set) var heldReads: [HomeScanRequest] = []
    private let holdsReads: Bool

    init(
      span: Int, gap: Bool = false, holdsReads: Bool = false, saved: Int? = nil,
      mutant: CollectionTimelineMutant? = nil, homeMutant: HomeTimelineMutant? = nil
    ) {
      self.holdsReads = holdsReads
      let count = 80 + span
      let posts = (1...count).map {
        Fix.event(
          $0 % 2 == 0 ? ScanRowTests.alice : ScanRowTests.bob, Int64($0) * 100,
          content: "post \($0) " + String(repeating: "word ", count: 4 + ($0 * 7) % 40))
      }
      let newest = Array(posts[(count - 20)...].reversed())
      let around = Array(posts[..<60].reversed())
      let source = HomeTimelineSource(authors: [ScanRowTests.alice, ScanRowTests.bob], mutant: homeMutant)
      source.start(
        HomeStoreWindow(read: HomeWindowRead(newest: newest, around: around, spanTotal: span, tailUnloaded: false)))
      if let saved {
        let order = Window.order(around[saved])
        let position = HomeSavedPosition(post: around[saved].id, offset: 0, marker: order)
        source.restore(HomeRestore(saved: position, order: order))
      }
      if gap, let edge = newest.last {
        // A relay's gap from inside the span up into the newest page: shown clipped at the top stretch's lower edge.
        // Its oldest end lies below the newer end's first page (the 100 newest of the span), so the row stays clipped
        // there after that page, and inside the older end's first page (the 100 oldest), which grows the lower stretch
        // over it: the gap then reaches into the lower stretch, and its row belongs at its oldest end.
        let lowest = posts[count - 20 - HomeStoreReads.pageLimit - 1].createdAt
        source.showGaps([(lowest + 50)...(edge.createdAt + 300)])
      }
      self.posts = posts
      self.newest = newest
      self.around = around
      self.source = source
      sim = ContainerSimulation(home: source, mutant: mutant)
      // R11 as the home source labels it, as in the home workload: a late insert is one the source calls late or one
      // between rows a batch kept, every removal can be late, and what a scan fill brings or takes is the tap's own.
      sim.isLateInsert = { [unowned source] in source.lateInsertedIDs.contains($0) }
      sim.isLateRemoval = { _ in true }
      sim.judgesLateInsertsByPosition = true
      sim.isAskedChange = { [weak self] batch, id in
        guard let self, batch.filledGaps.contains(HomeTimelineSource.scanRowID) else { return false }
        return batch.filledGaps.contains(id) || loaded.contains(id)
      }
      source.scanLoadRequested = { [weak self] request in
        guard let self else { return }
        if self.holdsReads { self.heldReads.append(request) } else { self.answer(request) }
      }
      source.spanCountsRequested = { [weak self] request in
        guard let self else { return }
        let total = self.between(request.above, request.below).count
        self.source.spanCounted(HomeSpanCounts(total: total, unread: 0), for: request)
      }
      source.rangeCountRequested = { [weak self] request in
        guard let self else { return }
        let count = self.posts.filter { request.range.contains(Self.order($0)) }.count
        self.source.rangeCounted(count, for: request)
      }
      sim.idle(3)
    }

    static func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

    /// The posts strictly between two read cursors, newest first.
    private func between(_ above: HomeOrder, _ below: HomeOrder) -> [Event] {
      posts.reversed().filter { above < Self.order($0) && Self.order($0) < below }
    }

    /// Answers the reads the source asked for since the last answer.
    func answerHeldReads() {
      let reads = heldReads
      heldReads.removeAll()
      for request in reads { answer(request) }
    }

    private func answer(_ request: HomeScanRequest) {
      let span = between(request.above, request.below)
      let limit = HomeStoreReads.pageLimit
      let page = Array(request.end == .newer ? span.prefix(limit) : span.suffix(limit))
      var read = HomeScanRead(request: request, page: page, reachedEnd: page.count < HomeStoreReads.pageLimit)
      read.remaining = span.count - page.count
      loaded += page.map { HomeTimelineSource.rowID($0.id) }
      source.scanLoaded(read)
    }

    /// One pixel of the list's screen.
    var pixel: Double { 1 / Double(max(1, sim.collectionView.traitCollection.displayScale)) }

    /// Scrolls, finger down, until row `id`'s top is `offset` below the ruler.
    func place(_ id: TimelineRowID, at offset: CGFloat) throws {
      sim.momentum.isTracking = true
      for _ in 0..<100 {
        let now = try #require(sim.offset(of: id), "\(id.rawValue) is not laid out")
        let delta = now - offset
        guard delta != 0 else { break }
        sim.step(scroll: max(-600, min(600, delta)))
      }
      sim.momentum.isTracking = false
      sim.idle(3)
      let landed = try #require(sim.offset(of: id))
      try #require(abs(landed - offset) < 0.01, "\(id.rawValue) placed at \(landed), not \(offset)")
    }

    /// Scrolls, finger down, by whole pixels until `distance` of the tap the list would read now lies in `0..<pixel`,
    /// and returns that tap. The place is judged in the list's own viewport (`loadTap`, between the insets) and with
    /// the row's height as the list has it then: a row far below the screen has the layout's estimate until it is
    /// measured on its way in, so a place worked out from its height before the scroll misses.
    func place(_ id: TimelineRowID, by distance: (TimelineLoadTap) -> Double) throws -> TimelineLoadTap {
      sim.momentum.isTracking = true
      for _ in 0..<100 {
        let tap = try #require(sim.controller.loadTap(id), "\(id.rawValue) is not laid out")
        let now = distance(tap)
        guard now < 0 || now >= pixel else { break }
        sim.step(scroll: CGFloat(max(-600, min(600, (now / pixel).rounded(.down) * pixel))))
      }
      sim.momentum.isTracking = false
      sim.idle(3)
      let tap = try #require(sim.controller.loadTap(id))
      let landed = distance(tap)
      try #require(landed >= 0 && landed < pixel, "\(id.rawValue) placed \(landed) pt off")
      return tap
    }

    /// Taps row `id` through the list and reads still until the read applied; returns the end the fill's batch named.
    /// `touching`: a finger is on the list for the rest of the tap's frame, which ends the tap's token before the fill.
    func tap(_ id: TimelineRowID, touching: Bool = false) -> HomeLoadEnd? {
      var end: HomeLoadEnd?
      let observer = source.addApplyObserver { batch in
        let scan = HomeTimelineSource.scanRowID
        if batch.filledGaps.contains(scan) { end = batch.end(of: scan) }
      }
      defer { source.removeApplyObserver(observer) }
      sim.begin("tap", moving: false)
      sim.step {
        self.sim.controller.loadRowTapped(id)
        self.sim.momentum.isTracking = touching
      }
      sim.momentum.isTracking = false
      sim.idle(4)
      return end
    }

    func index(_ id: TimelineRowID) -> Int? { source.rowIDs.firstIndex(of: id) }

    /// The row the list's R6 rule keeps in place now.
    var anchor: TimelineRowID? { sim.controller.compensationReference()?.id }
  }
}
