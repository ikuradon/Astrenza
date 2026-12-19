import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A pull to refresh on a home list shorter than the screen (decision 0002, "Hold" and "End of a list"): the refresh
/// brings nothing and the control ends with its band shown, the whole band (at the list's top) or a part of it (the
/// user scrolled as far into the band as the short list allows). UIKit takes the list back to the content's top
/// (`ContainerSimulation.closeRefreshBand`), and two long posts from the live stream arrive meanwhile. The closing hold
/// keeps them until that return ended; then they land above the post being read, compensated, and since the rows below
/// the ruler no longer fill the screen, the same update adds the shortfall as end space, so UIKit does not clamp the
/// offset. The post being read stays within 1 pt, the pill counts both posts, every frame shows a post, and the content
/// ends on the pixel grid.
@MainActor
@Suite(.serialized)
struct HomeRefreshEndSpaceTests {
  typealias Fix = HomeFixtures

  /// How much of the band the list shows when the control ends.
  enum Band: String, CustomTestStringConvertible, Sendable {
    /// The whole band: the control ended at the list's top.
    case whole
    /// A part of it: the list scrolled into the band as far as its short content allows, but a point.
    case part

    var testDescription: String { rawValue }
  }

  /// The posts at the list's top, newest first, by the refresh tests' author: `texts` text posts, then a single picture
  /// whose `dim` gives its box `aspect` (hundredths of its width over its height).
  static func page(texts: Int, aspect: Int) -> [Event] {
    let text = (0..<texts).map { Fix.event(HomeRefreshTests.author, 3_000 - 10 * Int64($0)) }
    return text + [picture(2_000, aspect: aspect)]
  }

  static func picture(_ second: Int64, aspect: Int) -> Event {
    let url = "https://media.example.com/short-list-\(second).jpg"
    let tags: [NostrKit.Tag] = [["imeta", "url \(url)", "dim \(aspect)x100"]]
    return Fix.event(HomeRefreshTests.author, second, tags: tags, content: url)
  }

  /// A page whose rows end inside the band's height above the screen's bottom: shorter than the screen, so the posts
  /// that land above the post being read leave end space, but less than the band shorter, so the list can rest with a
  /// part of the band shown (a list shorter still bounces back to the band's top). Sized from live rows: a text post's
  /// height and a single picture's (its box takes the column's width at every aspect used here), measured once, give
  /// the picture's aspect for rows ending 30 pt above the screen's bottom.
  static func shortPage() throws -> [Event] {
    let measured = page(texts: 1, aspect: 300) + [picture(1_000, aspect: 150)]
    let source = HomeTimelineSource(authors: [HomeRefreshTests.author])
    source.start(measured, cut: false)
    source.tick(now: 1)
    let sim = ContainerSimulation(home: source)
    defer { sim.tearDown() }
    sim.idle(3)
    let heights = try source.rowIDs.map { id in
      try #require(sim.controller.heightCache?.isMeasured(id) == true ? EndSpaceTests.height(id, in: sim) : nil)
    }
    let text = heights[0]
    // A picture box's height is the column's width over its aspect: 1/3 of it at 300, 2/3 at 150.
    let width = 3 * (heights[2] - heights[1])
    let frame = heights[1] - width / 3
    let target = sim.viewport.height - 30
    for texts in 1...8 {
      let box = target - CGFloat(texts) * text - frame
      let aspect = Int((100 * width / box).rounded())
      guard (HomeMediaLayout.capAspect + 5)...(HomeMediaLayout.imageAspects.upperBound) ~= aspect else { continue }
      return page(texts: texts, aspect: aspect)
    }
    Issue.record("no page fits: text \(text), picture width \(width), frame \(frame), target \(target)")
    return page(texts: 1, aspect: 300)
  }

  /// Two long posts arrive in the sixth frame of the band's return. Under `partialBandNotHeld` a part of the band arms
  /// no hold: the posts apply during the return and its next frame undoes their compensation. Under `endShrinkClamped`
  /// they land after the return but get no end space, and UIKit clamps the offset: the post being read moves down.
  @Test(
    arguments: [
      (Band.whole, nil), (.part, nil), (.part, .partialBandNotHeld), (.whole, .endShrinkClamped),
      (.part, .endShrinkClamped),
    ] as [(Band, CollectionTimelineMutant?)])
  func postsArrivingWhileTheBandOfAShortListClosesLandAboveThePostBeingReadWithEndSpace(
    band: Band, mutant: CollectionTimelineMutant?
  ) async throws {
    let pulled = try await HomeRefreshTests.pull(mutant: mutant, page: Self.shortPage())
    defer { pulled.sim.tearDown() }
    let sim = pulled.sim
    let controller = sim.controller
    try await Self.end(showing: band, of: pulled)
    let closing = controller.momentum.isClosing
    let fresh = HomeRefreshPartialBandTests.fresh
    let freshRows = fresh.map { HomeTimelineSource.rowID($0.id) }
    var landedDuringReturn = false
    var framesWithoutAPost = 0
    let countEmpty = { if sim.visibleRows().isEmpty { framesWithoutAPost += 1 } }
    sim.begin("band closes", moving: true)
    sim.closeRefreshBand { frame in
      countEmpty()
      if frame == 6 { pulled.source.receive(fresh) }
      if frame > 1, freshRows.contains(where: { pulled.source.index(of: $0) != nil }) { landedDuringReturn = true }
    }
    sim.idle(5) { _ in countEmpty() }
    countEmpty()
    #expect(freshRows.allSatisfy { pulled.source.index(of: $0) != nil }, "the posts did not land: \(sim.state())")
    let offset = try #require(sim.offset(of: pulled.top))
    let rested = abs(offset) <= ContainerSimulation.threshold
    switch mutant {
    case nil:
      #expect(closing, "no closing hold armed")
      #expect(!landedDuringReturn, "the posts landed while the band closed")
      #expect(rested, "the post being read moved: \(sim.state())")
      #expect(freshRows.allSatisfy { (sim.offset(of: $0) ?? 0) < 0 }, "a new post below the ruler")
      #expect(pulled.source.readingAnchor?.rowID == pulled.top)
      #expect(pulled.source.newPostsCount == 2, "the pill counts \(pulled.source.newPostsCount)")
      #expect(framesWithoutAPost == 0, "\(framesWithoutAPost) frames showed no post")
      EndSpaceTests.expectKept(.init(id: pulled.top, offset: 0), in: sim, mutant: nil)
    case .partialBandNotHeld?:
      #expect(!closing, "the mutant armed the closing hold")
      #expect(landedDuringReturn, "the mutant held the posts")
      #expect(!rested, "the mutant kept the post being read: \(sim.state())")
      #expect(sim.violations.contains { $0.kind == .anchorMoved }, "\(sim.violations.map(\.description))")
      #expect(sim.violations.contains { $0.kind == .changedWhileBandCloses })
    case let mutant?:
      #expect(closing && !landedDuringReturn, "closing \(closing), landed during the return \(landedDuringReturn)")
      #expect(controller.layout.endSpace == 0, "the mutant added end space")
      EndSpaceTests.expectKept(.init(id: pulled.top, offset: 0), in: sim, mutant: mutant)
    }
  }

  // MARK: Steps

  /// The refresh ends with nothing, which ends the control with `band` shown: at the list's top, or, for a part, after
  /// the user dragged the list into the band to a point short of the largest offset the rows allow and lifted the
  /// finger at rest.
  static func end(showing band: Band, of pulled: HomeRefreshTests.Pulled) async throws {
    let sim = pulled.sim
    let controller = sim.controller
    let rows = controller.layout.top(of: controller.layout.count)
    let topWithoutBand = -(sim.collectionView.adjustedContentInset.top - pulled.band)
    // The part of the band the list shows at least: at the largest offset its rows allow.
    let leastShown = topWithoutBand - controller.maximumOffsetY(contentHeight: rows)
    try #require(
      leastShown > 1 && leastShown < pulled.band - 2, "\(leastShown) pt of the band at least: \(sim.state())")
    try #require(controller.layout.endSpace == 0, "end space before the posts: \(sim.state())")
    switch band {
    case .whole:
      sim.begin("refresh ends at the top", moving: false)
      try await HomeRefreshTests.endFetch(pulled)
      sim.step()
      try #require(sim.collectionView.refreshControl === pulled.control, "the control ended away from the list's top")
    case .part:
      _ = try await HomeRefreshPartialBandTests.endShowing(leastShown.rounded(.up) + 1, of: pulled)
    }
    try #require(!pulled.control.isRefreshing, "the control kept spinning")
  }
}
