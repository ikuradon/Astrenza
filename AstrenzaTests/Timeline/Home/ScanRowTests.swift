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
    let heard = LoadRowExceptionTests.Heard(window.source)

    let end = window.tap(scan, touching: touching)

    #expect(end == .older)
    if touching {
      #expect(heard.ends == [.touch] && heard.fills.isEmpty, "the touch did not end the tap's token")
    } else {
      #expect(heard.ends.isEmpty && heard.fills.count == 1, "the fill applied without its token")
      #expect(heard.fills.first?.exception == true && heard.fills.first?.kept == neighbour, "no exception ran")
    }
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
