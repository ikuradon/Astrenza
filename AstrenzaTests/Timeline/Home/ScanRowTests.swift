import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The scan row in the frame-stepped container (decision 0002, "Gap load"; decision 0005, "The window's shape"): a tap
/// loads the end the row's place names (`LoadEnd.at`, by the row's midpoint against the middle of the area between the
/// insets: strictly above it the older end, at or below it the newer end), the posts of the newer end land above the
/// row and those of the older end below it, and the post being read stays within 1 pt. When the row is the row the
/// list keeps in place, an older end keeps the row's lower neighbour, also when the row leaves in the fill's batch; a
/// gap row at the top stretch's lower edge as that row keeps its place for an older end, and the row above it for a
/// newer end, which fills it along.
@MainActor
@Suite(.serialized)
struct ScanRowTests {
  typealias Fix = HomeFixtures
  static let alice = Fix.key(1)
  static let bob = Fix.key(2)

  /// Where the scan row is when it is tapped.
  enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Its top 10 pt above the ruler: the row the list keeps in place.
    case top
    /// Its top a quarter down the area between the insets.
    case upperHalf
    /// Its top 10 pt above the middle of the area between the insets, its midpoint below it.
    case lowerHalf
    /// Its midpoint at the middle, or less than a pixel below it (the list's offset is on the pixel grid): the
    /// boundary, which belongs to the newer end.
    case middle

    var testDescription: String { rawValue }

    var end: HomeLoadEnd { self == .top || self == .upperHalf ? .older : .newer }
  }

  /// A window of 20 newest posts, a span of `span` posts and 60 posts around the saved one, 100 s apart, by alice and
  /// bob, of several heights; the scan row's reads answered from those posts at once, or, with `holdsReads`, when the test
  /// answers them (`answerHeldReads()`).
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

    init(span: Int, gap: Bool = false, holdsReads: Bool = false, mutant: CollectionTimelineMutant? = nil) {
      self.holdsReads = holdsReads
      let count = 80 + span
      let posts = (1...count).map {
        Fix.event(
          $0 % 2 == 0 ? ScanRowTests.alice : ScanRowTests.bob, Int64($0) * 100,
          content: "post \($0) " + String(repeating: "word ", count: 4 + ($0 * 7) % 40))
      }
      let newest = Array(posts[(count - 20)...].reversed())
      let around = Array(posts[..<60].reversed())
      let source = HomeTimelineSource(authors: [ScanRowTests.alice, ScanRowTests.bob])
      source.start(
        HomeStoreWindow(read: HomeWindowRead(newest: newest, around: around, spanTotal: span, tailUnloaded: false)))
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
      sim.idle(3)
    }

    private func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

    /// The posts strictly between two read cursors, newest first.
    private func between(_ above: HomeOrder, _ below: HomeOrder) -> [Event] {
      posts.reversed().filter { above < order($0) && order($0) < below }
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

  /// A tap from each place loads the end it names; the newer end's posts land above the row, the older end's below
  /// it; the post at the top of the screen stays within 1 pt for the newer end, and the row's lower neighbour for the
  /// older end: as the row the list keeps in place, or by the upper-half exception, since nothing ended the tap's token
  /// before its fill. The `endByEntryEdge` mutant decides by the row's top and loads the older end from the lower
  /// half.
  @Test(arguments: Place.allCases, [nil, CollectionTimelineMutant.endByEntryEdge])
  func aTapLoadsTheEndItsPlaceNamesAndKeepsThePostBeingRead(
    place: Place, mutant: CollectionTimelineMutant?
  ) throws {
    let window = Window(span: 120, mutant: mutant)
    defer { window.sim.tearDown() }
    let scan = HomeTimelineSource.scanRowID
    let tap: TimelineLoadTap
    switch place {
    case .top:
      try window.place(scan, at: -10)
      tap = try #require(window.sim.controller.loadTap(scan))
    case .upperHalf:
      tap = try window.place(scan) { $0.rowMinY - ($0.viewportMinY + ($0.viewportMaxY - $0.viewportMinY) / 4) }
    case .lowerHalf:
      tap = try window.place(scan) { $0.rowMinY - ($0.middle - 10) }
    case .middle:
      tap = try window.place(scan) { $0.rowMiddle - $0.middle }
    }
    try #require((tap.rowMiddle < tap.middle) == (place.end == .older), "the row's midpoint is on the wrong side")
    if place == .lowerHalf || place == .middle {
      try #require(tap.rowMinY < tap.middle, "the row's top is not above the middle")
    }
    let scanIndex = try #require(window.index(scan))
    let lowerNeighbour = window.source.rowIDs[scanIndex + 1]
    let anchor = try #require(window.anchor)
    try #require((anchor == scan) == (place == .top), "the row the list keeps in place is \(anchor.rawValue)")
    let kept = place.end == .older ? lowerNeighbour : anchor
    let before = try #require(window.sim.offset(of: kept))

    let end = window.tap(scan)

    // The mutant decides by the row's top: it differs only where the top and the midpoint lie in different halves.
    let differs = mutant == .endByEntryEdge && (place == .lowerHalf || place == .middle)
    if differs {
      #expect(end == .older, "the mutant loaded the \(String(describing: end)) end")
      return
    }
    #expect(end == place.end)
    #expect(!window.loaded.isEmpty)
    let row = try #require(window.index(scan))
    let below = try #require(window.index(lowerNeighbour))
    for post in window.loaded {
      let index = try #require(window.index(post), "\(post.rawValue) got no row")
      if place.end == .newer {
        #expect(index < row, "a post of the newer end below the scan row")
      } else {
        #expect(index > row && index < below, "a post of the older end outside the scan row and its neighbour")
      }
    }
    let after = try #require(window.sim.offset(of: kept))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(kept.rawValue) moved \(after - before) pt")
    #expect(window.sim.violations.isEmpty, "\(window.sim.violations.prefix(3))")
  }

  /// The scan row as the row the list keeps in place, and the read that empties the span: the stretches merge and the
  /// row leaves in the fill's batch, and the row's lower neighbour stays within 1 pt with the posts above it: by the
  /// upper-half exception, and by the usual rule once a touch ended the tap's token. The `olderEndKeepsAbove` mutant
  /// breaks the usual rule: it keeps the post above the row instead, and the post being read moves down by the posts
  /// loaded.
  @Test(arguments: zip([false, true, true], [nil, nil, CollectionTimelineMutant.olderEndKeepsAbove]))
  func theScanRowLeavingInTheFillKeepsItsLowerNeighbour(touching: Bool, mutant: CollectionTimelineMutant?) throws {
    let window = Window(span: 30, mutant: mutant)
    defer { window.sim.tearDown() }
    let scan = HomeTimelineSource.scanRowID
    try window.place(scan, at: -10)
    try #require(window.anchor == scan, "the scan row is not the row the list keeps in place")
    let scanIndex = try #require(window.index(scan))
    let neighbour = window.source.rowIDs[scanIndex + 1]
    let before = try #require(window.sim.offset(of: neighbour))

    let end = window.tap(scan, touching: touching)

    #expect(end == .older)
    if touching { #expect(window.sim.controller.tapToken == nil, "the touch did not end the tap's token") }
    #expect(window.index(scan) == nil, "the scan row did not leave")
    #expect(window.loaded.count == 30)
    let after = try #require(window.sim.offset(of: neighbour))
    if mutant == nil {
      #expect(abs(after - before) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(after - before) pt")
      #expect(window.sim.violations.isEmpty, "\(window.sim.violations.prefix(3))")
    } else {
      #expect(after - before > ContainerSimulation.threshold, "the mutant kept the lower neighbour")
    }
  }

  /// A gap row at the top stretch's lower edge as the row the list keeps in place, right above the scan row. A newer
  /// end (as a source asks for it) fills the gap row along and lands above it: the row above the gap row stays. An
  /// older end tapped from there grows the lower stretch over the gap's oldest end: in the fill's batch the gap row
  /// leaves and comes back at that end among the loaded posts under its next id, both named as filled from the older
  /// end, so the first row below the scan row that stays keeps its place.
  @Test(arguments: [HomeLoadEnd.newer, .older])
  func aGapRowAtTheTopStretchsLowerEdgeAsTheReference(end: HomeLoadEnd) throws {
    let window = Window(span: 120, gap: true)
    defer { window.sim.tearDown() }
    let scan = HomeTimelineSource.scanRowID
    let row = try #require(window.index(scan))
    let gap = window.source.rowIDs[row - 1]
    try #require(HomeGap.lowerBound(of: gap) != nil, "no gap row right above the scan row")
    try window.place(gap, at: -10)
    try #require(window.anchor == gap, "the gap row is not the row the list keeps in place")
    let kept = window.source.rowIDs[end == .newer ? row - 2 : row + 1]
    let before = try #require(window.sim.offset(of: kept))

    var loaded: HomeLoadEnd?
    let observer = window.source.addApplyObserver { batch in
      if batch.filledGaps.contains(scan) { loaded = batch.end(of: scan) }
    }
    defer { window.source.removeApplyObserver(observer) }
    window.sim.begin("tap", moving: false)
    if end == .newer {
      window.sim.step { window.source.loadGap(scan, end: .newer) }
    } else {
      try #require(window.sim.controller.loadTap(scan)?.end == .older)
      window.sim.step { window.sim.controller.loadRowTapped(scan) }
    }
    window.sim.idle(4)

    #expect(loaded == end)
    let after = try #require(window.sim.offset(of: kept))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(kept.rawValue) moved \(after - before) pt")
    if end == .newer {
      let gapIndex = try #require(window.index(gap))
      #expect(window.index(scan) == gapIndex + 1, "the gap row is not right above the scan row")
      for post in window.loaded {
        #expect(try #require(window.index(post)) < gapIndex, "a post of the newer end below the gap row")
      }
    } else {
      #expect(window.index(gap) == nil, "the gap row stayed above the scan row")
      let lower = try #require(HomeGap.lowerBound(of: gap))
      let moved = try #require(window.source.rowIDs.first { HomeGap.lowerBound(of: $0) == lower })
      let movedIndex = try #require(window.index(moved))
      let scanIndex = try #require(window.index(scan))
      for post in window.loaded {
        let index = try #require(window.index(post))
        let newer = try #require(window.source.order(post)).createdAt > lower
        #expect(index > scanIndex && (index < movedIndex) == newer, "\(post.rawValue) is on the wrong side")
      }
    }
    #expect(window.sim.violations.isEmpty, "\(window.sim.violations.prefix(3))")
  }
}

extension TimelineLoadTap {
  /// The middle of the area between the insets, and the row's midpoint, as `LoadEnd.at` compares them.
  fileprivate var middle: Double { (viewportMinY + viewportMaxY) / 2 }
  fileprivate var rowMiddle: Double { (rowMinY + (rowMinY + rowHeight)) / 2 }
}
