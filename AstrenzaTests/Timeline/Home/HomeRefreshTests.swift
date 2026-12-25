import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A pull to refresh at the top of the home list (TL-1 b, decision 0002 "Home on the account's sync"): the posts the
/// refresh brings land above the post the pull left one band below the ruler, compensated, while the control is still
/// open; the control then ends away from the list's top and moves nothing, and the pill counts the new posts. Both
/// orders of the two main-actor jobs after the refresh's fetch returned run explicitly: the tick that applies the rows
/// first, or the refresh's end first (its rows still queued for the next tick). A control ended at the list's top makes
/// UIKit, in the app, animate the offset back to the content's top, setting each frame's offset from where it started,
/// over any compensation made meanwhile, so rows applied then push the post down. The simulation runs no UIKit
/// animation of its own: the control's end away from the top is checked directly, and the band's closing after an end
/// at the top is scripted as UIKit runs it (`ContainerSimulation.closeRefreshBand`), so a post applied while it closes
/// moves the post being read there too. The UI tests check the post on screen.
@MainActor
@Suite(.serialized)
struct HomeRefreshTests {
  typealias Fix = HomeFixtures

  enum Order: String, CaseIterable, CustomTestStringConvertible {
    case rowsFirst
    case refreshEndFirst

    var testDescription: String { rawValue }
  }

  /// The fetch a pull runs, returning when the test opens it.
  @MainActor
  final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var waiting = false

    func wait() async {
      waiting = true
      await withCheckedContinuation { continuation = $0 }
    }

    func open() {
      continuation?.resume()
      continuation = nil
    }
  }

  /// A list pulled at its top, its fetch running.
  struct Pulled {
    let sim: ContainerSimulation
    let source: HomeTimelineSource
    let gate: Gate
    let control: UIRefreshControl
    /// The post at the top before the pull.
    let top: TimelineRowID
    /// Its offset from the ruler while the control spins.
    let spinning: CGFloat
    /// The control's band: what it adds to the content inset while it refreshes.
    let band: CGFloat
  }

  static let author = Fix.key(1)

  /// What a refresh that ends at the list's top brought.
  enum BandRefresh: String, CustomTestStringConvertible, Sendable {
    /// Nothing (also a refresh that failed).
    case empty
    /// Only a post that lands between shown posts on screen.
    case lateOnly

    var testDescription: String { rawValue }
  }

  /// Long enough that a post's row is more than twice the control's band, so the band never shows more than half of
  /// it and R6 never reads it there.
  static let longText = (1...90).map { "word\($0)" }.joined(separator: " ")

  /// Two posts newer than every shown one; short, the older one has no text at all: with its name lines and buttons
  /// alone its row is less than twice the control's band.
  static func newPosts(long: Bool) -> [Event] {
    [
      Fix.event(author, 3_200, content: long ? "newest " + longText : "newest"),
      Fix.event(author, 3_100, content: long ? "older " + longText : " "),
    ]
  }

  @Test(arguments: Order.allCases)
  func theNewPostsLandAboveThePostThePullLeftAndThePillCountsThem(order: Order) async throws {
    let pulled = try await Self.pull()
    defer { pulled.sim.tearDown() }
    let fresh = Self.newPosts(long: true)
    try await Self.land(fresh, pulled, order: order)
    let sim = pulled.sim
    let offset = try #require(sim.offset(of: pulled.top))
    #expect(abs(offset - pulled.spinning) <= ContainerSimulation.threshold, "the post moved: \(sim.state())")
    #expect(!pulled.control.isRefreshing, "the control kept spinning")
    // Ended away from the list's top (the rows' compensation scrolled it there): replaced by a control that is not
    // refreshing. A control ended at the top would take the list back to the content's top over the new posts.
    #expect(sim.collectionView.refreshControl !== pulled.control, "the control ended at the list's top")
    #expect(sim.collectionView.contentOffset.y >= -sim.collectionView.adjustedContentInset.top, "\(sim.state())")
    #expect(pulled.source.unreadCount == 2, "the pill counts \(pulled.source.unreadCount)")
    #expect(pulled.source.readingAnchor?.rowID == pulled.top)
    for post in fresh {
      let row = HomeTimelineSource.rowID(post.id)
      #expect(Self.height(row, in: sim) > 2 * pulled.band, "a long post shorter than twice the band")
      #expect((sim.offset(of: row) ?? 0) < 0, "a new post below the ruler")
    }
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// The `refreshEndsBeforeRows` mutant ends the control as soon as the refresh's fetch returned, its rows still
  /// queued: the control ends at the list's top, where UIKit, in the app, takes the list back to its top. The case
  /// checks that end, which the cases above rule out; it does not run UIKit's return.
  @Test func theRefreshEndsBeforeRowsMutantEndsTheControlAtTheListsTop() async throws {
    let pulled = try await Self.pull(mutant: .refreshEndsBeforeRows)
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    sim.begin("refresh lands, the control ending first", moving: false)
    pulled.source.receive(Self.newPosts(long: true))
    try await Self.endFetch(pulled)
    sim.step()
    #expect(!pulled.control.isRefreshing, "the mutant kept the control spinning")
    #expect(sim.collectionView.refreshControl === pulled.control, "the mutant's control ended away from the top")
    #expect(sim.collectionView.contentOffset.y < -sim.collectionView.adjustedContentInset.top, "\(sim.state())")
  }

  /// A new post short enough that the band shows more than half of it is read there (R6 and the unread rule,
  /// unchanged): the pill counts the other one. The post the pull left still does not move.
  @Test(arguments: Order.allCases)
  func aShortNewPostTheBandShowsMoreThanHalfOfIsRead(order: Order) async throws {
    let pulled = try await Self.pull()
    defer { pulled.sim.tearDown() }
    let fresh = Self.newPosts(long: false)
    try await Self.land(fresh, pulled, order: order)
    let sim = pulled.sim
    let older = HomeTimelineSource.rowID(fresh[1].id)
    try #require(Self.height(older, in: sim) < 2 * pulled.band, "the short post is not shorter than twice the band")
    let offset = try #require(sim.offset(of: pulled.top))
    #expect(abs(offset - pulled.spinning) <= ContainerSimulation.threshold, "the post moved: \(sim.state())")
    #expect(sim.collectionView.refreshControl !== pulled.control, "the control ended at the list's top")
    #expect(pulled.source.readingAnchor?.rowID == older)
    #expect(pulled.source.unreadCount == 1, "the pill counts \(pulled.source.unreadCount)")
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  /// A refresh that brings nothing (or fails) ends in the tick after its fetch returned, with nothing moved until then.
  /// It ends at the list's top, so UIKit closes the band (the case below).
  @Test func aRefreshThatBringsNothingEnds() async throws {
    let pulled = try await Self.pull()
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    sim.begin("refresh ends", moving: false)
    try await Self.endFetch(pulled)
    let offset = try #require(sim.offset(of: pulled.top))
    #expect(abs(offset - pulled.spinning) <= ContainerSimulation.threshold, "\(sim.state())")
    sim.step()
    #expect(!pulled.control.isRefreshing, "the control kept spinning")
    #expect(pulled.source.unreadCount == 0)
  }

  /// A refresh that brings nothing, or only a post that belongs below the newest one, ends at the list's top, and UIKit
  /// closes the band. A top post from the live stream that arrives while it closes (about 100 ms after the end) waits until the
  /// list rests at its top, then lands above the post being read, compensated: the post rests where it rested before
  /// the pull, and the pill counts the new post. Under the `bandClosingNotHeld` mutant the post applies while the band
  /// closes, and UIKit's animation takes the list on to its top over the compensation.
  @Test(arguments: [
    (BandRefresh.empty, nil), (.lateOnly, nil), (.empty, CollectionTimelineMutant.bandClosingNotHeld),
  ])
  func aTopPostArrivingWhileTheBandClosesLandsOnceTheListRestsAtItsTop(
    refresh: BandRefresh, mutant: CollectionTimelineMutant?
  ) async throws {
    let pulled = try await Self.pull(mutant: mutant)
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    sim.begin("refresh ends at the top", moving: false)
    // Between the old top and the post below it, on screen: the pull shows it.
    let late = Fix.event(Self.author, 2_950, content: "late")
    if refresh == .lateOnly { pulled.source.receive([late]) }
    try await Self.endFetch(pulled)
    sim.step()
    sim.step()
    try #require(!pulled.control.isRefreshing, "the control kept spinning")
    try #require(sim.collectionView.refreshControl === pulled.control, "the control ended away from the list's top")
    let shown = pulled.source.index(of: HomeTimelineSource.rowID(late.id))
    #expect(shown == (refresh == .lateOnly ? 1 : nil), "\(sim.state())")
    let fresh = Fix.event(Self.author, 3_200, content: "newest " + Self.longText)
    let row = HomeTimelineSource.rowID(fresh.id)
    var landedAboveTop = false
    sim.begin("band closes", moving: true)
    sim.closeRefreshBand { frame in
      if frame == 6 { pulled.source.receive([fresh]) }
      if frame > 1, pulled.source.index(of: row) != nil { landedAboveTop = true }
    }
    sim.idle(5)
    let offset = try #require(sim.offset(of: pulled.top))
    let rested = abs(offset - (pulled.spinning - pulled.band)) <= ContainerSimulation.threshold
    if mutant == nil {
      #expect(!landedAboveTop, "the post landed while the band closed")
      #expect(pulled.source.index(of: row) != nil, "the post did not land once the list rested at its top")
      #expect(rested, "the post being read moved: \(sim.state())")
      #expect((sim.offset(of: row) ?? 0) < 0, "the new post is below the ruler")
      #expect(pulled.source.readingAnchor?.rowID == pulled.top)
      #expect(pulled.source.unreadCount == 1, "the pill counts \(pulled.source.unreadCount)")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
    } else {
      #expect(landedAboveTop, "the mutant held the post")
      #expect(!rested, "the mutant kept the post being read: \(sim.state())")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
      #expect(sim.violations.contains { $0.kind == .changedWhileBandCloses })
    }
  }

  /// The user drags the list down while the control spins and lets it coast: the refresh's posts arrive and its fetch
  /// returns during the momentum. They wait (the hold), the control keeps spinning out of view, and when the momentum
  /// ends they land, compensated, and the control ends.
  @Test func aRefreshEndingDuringAMomentumEndsAfterItsHeldRowsLand() async throws {
    let pulled = try await Self.pull()
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    sim.begin("drag down while refreshing", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<20 { sim.step(scroll: 20) }
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    sim.step(scroll: 10)
    let fresh = Self.newPosts(long: true)
    pulled.source.receive(fresh)
    try await Self.endFetch(pulled)
    for _ in 0..<5 { sim.step(scroll: 5) }
    #expect(pulled.source.index(of: HomeTimelineSource.rowID(fresh[0].id)) == nil, "the rows landed mid-momentum")
    #expect(pulled.control.isRefreshing, "the control ended while the refresh's rows were held")
    sim.momentum.isDecelerating = false
    sim.idle(5)
    #expect(pulled.source.index(of: HomeTimelineSource.rowID(fresh[0].id)) != nil, "the held rows did not land")
    #expect(!pulled.control.isRefreshing, "the control kept spinning")
    #expect(pulled.source.unreadCount == 2)
    #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
  }

  // MARK: Steps

  /// `page` (thirty posts unless given, by `author`), the list at its top; pulled down past the control's threshold and
  /// let go, its fetch running until the gate opens, settled with the control spinning.
  static func pull(mutant: CollectionTimelineMutant? = nil, page: [Event]? = nil) async throws -> Pulled {
    let page = page ?? (1...30).map { Fix.event(author, Int64($0) * 100) }
    let source = HomeTimelineSource(authors: [author])
    source.start(page, cut: false)
    let gate = Gate()
    source.refreshAction = { _ in await gate.wait() }
    let sim = ContainerSimulation(home: source, mutant: mutant)
    sim.idle(5)
    let top = source.rowIDs[0]
    let atTop = try #require(sim.offset(of: top))
    try #require(abs(atTop) <= ContainerSimulation.threshold, "the list is not at its top: \(sim.state())")
    let control = try #require(sim.collectionView.refreshControl, "no refresh control")
    let inset = sim.collectionView.adjustedContentInset.top
    sim.beginSetup("pull")
    sim.momentum.isTracking = true
    for _ in 0..<9 { sim.step(scroll: -10) }
    control.beginRefreshing()
    sim.controller.refreshControlDidTrigger()
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    let rest = -sim.collectionView.adjustedContentInset.top
    for _ in 0..<20 where sim.collectionView.contentOffset.y < rest {
      sim.step(scroll: min(10, rest - sim.collectionView.contentOffset.y))
    }
    sim.momentum.isDecelerating = false
    sim.idle(5)
    for _ in 0..<100 where !gate.waiting { await Task.yield() }
    try #require(gate.waiting && source.isRefreshing, "the pull ran no fetch")
    try #require(control.isRefreshing, "the control is not refreshing")
    let band = sim.collectionView.adjustedContentInset.top - inset
    let spinning = try #require(sim.offset(of: top))
    try #require(band > 0 && abs(spinning - band) <= ContainerSimulation.threshold, "\(band) \(sim.state())")
    return Pulled(
      sim: sim, source: source, gate: gate, control: control, top: top, spinning: spinning, band: band)
  }

  /// The refresh stores `fresh` and its fetch returns; the rows apply in the tick after (`rowsFirst`: the tick runs
  /// between the two), then a few idle frames.
  static func land(_ fresh: [Event], _ pulled: Pulled, order: Order) async throws {
    let sim = pulled.sim
    sim.begin("refresh lands \(order.rawValue)", moving: false)
    pulled.source.receive(fresh)
    switch order {
    case .rowsFirst:
      sim.step()
      #expect(pulled.control.isRefreshing, "the control ended before the fetch returned")
      try await endFetch(pulled)
      sim.step()
    case .refreshEndFirst:
      try await endFetch(pulled)
      sim.step()
    }
    sim.idle(5)
    let landed = fresh.allSatisfy { pulled.source.index(of: HomeTimelineSource.rowID($0.id)) != nil }
    try #require(landed, "the refresh's posts did not land")
  }

  /// Opens the fetch and waits until the source's refresh ended (no frame runs meanwhile).
  static func endFetch(_ pulled: Pulled) async throws {
    pulled.gate.open()
    for _ in 0..<100 where pulled.source.isRefreshing { await Task.yield() }
    try #require(!pulled.source.isRefreshing, "the refresh did not end")
  }

  static func height(_ id: TimelineRowID, in sim: ContainerSimulation) -> CGFloat {
    guard let index = sim.controller.indexByID[id] else { return 0 }
    return sim.controller.layout.heights[index]
  }
}
