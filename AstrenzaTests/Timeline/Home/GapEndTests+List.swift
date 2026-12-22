import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// The list the gap end cases run on.
extension GapEndTests {
  /// A gap load a source asked for.
  struct Request {
    let id: TimelineRowID
    let range: ClosedRange<Int64>
    let end: GapEnd
  }

  /// A home list (or a profile list) of 40 newer and 40 older posts with the gap row between them, in the container,
  /// its gap loads answered by the test. `newer` replaces the newer page (from the 40 it would have), and `extraGaps`
  /// shows more gap rows. `saved`: a relaunch at that position, whose unread range the list counts among its posts.
  @MainActor
  final class GapList {
    let source: HomeTimelineSource
    let sim: ContainerSimulation
    /// The gap loads the source asked for, and the batches it applied.
    private(set) var requests: [Request] = []
    private(set) var batches: [TimelineApplyBatch] = []
    /// The posts the store holds: the pages, and what the test delivered since.
    private(set) var stored: [Event]

    init(
      profile: Bool = false, homeMutant: HomeTimelineMutant? = nil, mutant: CollectionTimelineMutant? = nil,
      extraGaps: [ClosedRange<Int64>] = [], saved: HomeSavedPosition? = nil, newer page: ([Event]) -> [Event] = { $0 }
    ) {
      let author = GapEndTests.alice
      let other = profile ? author : GapEndTests.bob
      let newer: [Event] = page(GapEndTests.page(from: 100_000, author, other))
      let older: [Event] = GapEndTests.page(from: 50_000, author, other)
      let shown: [Event] = newer + older
      let gaps = [GapEndTests.gap] + extraGaps
      let source =
        profile
        ? HomeTimelineSource(profile: ProfileHeader(author: author), tab: .replies, mutant: homeMutant)
        : HomeTimelineSource(authors: [GapEndTests.alice, GapEndTests.bob], mutant: homeMutant)
      if profile {
        source.start(shown, cut: false)
        source.showGaps(gaps)
      } else {
        source.showGaps(gaps)
        source.start(shown, cut: false)
      }
      if let saved {
        let post = shown.first { $0.id == saved.post }
        source.restore(HomeRestore(saved: saved, order: post.map { ScanRowTests.Window.order($0) }))
      }
      self.source = source
      stored = shown
      sim = ContainerSimulation(home: source, mutant: mutant)
      // R11 as the home source labels it, as in the home workload: a late insert is one the source calls late or one
      // between rows a batch kept, every removal can be late, and what a gap load brings or takes is the tap's own.
      sim.isLateInsert = { [unowned source] in source.lateInsertedIDs.contains($0) }
      sim.isLateRemoval = { _ in true }
      sim.judgesLateInsertsByPosition = true
      sim.isAskedChange = { [unowned source] batch, id in
        guard !batch.filledGaps.isEmpty else { return false }
        if HomeGap.lowerBound(of: id) != nil { return true }
        return source.post(id).map { post in gaps.contains { $0.contains(post.createdAt) } } ?? false
      }
      source.gapLoadRequested = { [weak self] id, range, end in
        self?.requests.append(Request(id: id, range: range, end: end))
      }
      source.addApplyObserver { [weak self] batch in self?.batches.append(batch) }
      source.rangeCountRequested = { [weak self] request in
        guard let self else { return }
        let count = self.stored.filter { request.range.contains(ScanRowTests.Window.order($0)) }.count
        self.source.rangeCounted(count, for: request)
      }
      sim.idle(3)
    }

    /// One pixel of the list's screen.
    var pixel: Double { 1 / Double(max(1, sim.collectionView.traitCollection.displayScale)) }

    /// The row the list's R6 rule keeps in place now.
    var anchor: TimelineRowID? { sim.controller.compensationReference()?.id }

    func index(_ id: TimelineRowID) -> Int? { source.rowIDs.firstIndex(of: id) }

    /// The row right below row `id`.
    func below(_ id: TimelineRowID) -> TimelineRowID? {
      index(id).flatMap { $0 + 1 < source.rowIDs.count ? source.rowIDs[$0 + 1] : nil }
    }

    /// Scrolls, finger down, until row `id`'s top is `offset` below the ruler.
    func place(_ id: TimelineRowID, at offset: CGFloat) throws {
      sim.beginSetup("place")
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
    /// and returns that tap: judged in the list's own viewport and with the row's height as the list has it then.
    func place(_ id: TimelineRowID, by distance: (TimelineLoadTap) -> Double) throws -> TimelineLoadTap {
      sim.beginSetup("place")
      sim.momentum.isTracking = true
      for _ in 0..<100 {
        let tap = try #require(sim.controller.loadTap(id), "\(id.rawValue) is not laid out")
        let now = distance(tap)
        guard now < 0 || now >= pixel else { break }
        let whole: Double = (now / pixel).rounded(.down) * pixel
        let step: Double = max(-600, min(600, whole))
        sim.step(scroll: CGFloat(step))
      }
      sim.momentum.isTracking = false
      sim.idle(3)
      let tap = try #require(sim.controller.loadTap(id))
      let landed = distance(tap)
      try #require(landed >= 0 && landed < pixel, "\(id.rawValue) placed \(landed) pt off")
      return tap
    }

    /// Places the gap row at `place`; returns the end the list's tap would pick there.
    func place(_ place: Place) throws -> HomeLoadEnd {
      let id = GapEndTests.gapID
      switch place {
      case .top:
        try self.place(id, at: -10)
      case .upperHalf:
        _ = try self.place(id) { (tap: TimelineLoadTap) -> Double in
          let quarter: Double = tap.viewportMinY + (tap.viewportMaxY - tap.viewportMinY) / 4
          return tap.rowMinY - quarter
        }
      case .lowerHalf:
        _ = try self.place(id) { (tap: TimelineLoadTap) -> Double in
          let middle: Double = (tap.viewportMinY + tap.viewportMaxY) / 2
          return tap.rowMinY - (middle + 10)
        }
      }
      return try #require(sim.controller.loadTap(id)).end
    }

    /// Taps the gap row through the list, in a frame of its own.
    func tap() {
      sim.begin("tap", moving: false)
      sim.step { self.sim.controller.loadRowTapped(GapEndTests.gapID) }
    }

    /// A finger rests on the list for a frame and lifts, without scrolling it.
    func touch() {
      sim.momentum.isTracking = true
      sim.step()
      sim.momentum.isTracking = false
      sim.step()
    }

    /// The store hands the source `events` in one frame, then a frame passes.
    func deliver(_ events: [Event]) {
      stored += events
      sim.step { self.source.receive(events) }
      sim.step()
    }

    /// The load ends in one frame (with `also` stored in it), with the gaps the sync reports after it.
    func end(gaps: [ClosedRange<Int64>], cut: Bool = false, also: [Event] = []) {
      sim.step {
        if !also.isEmpty { self.source.receive(also) }
        self.source.gapLoadEnded(GapEndTests.gapID, failure: nil, gaps: gaps, cut: cut)
      }
    }

    /// The batches since `count` that inserted any of `posts`.
    func batchesInserting(_ posts: [TimelineRowID], since count: Int) -> [TimelineApplyBatch] {
      batches[count...].filter { batch in batch.insertedIDs.contains { posts.contains($0) } }
    }
  }
}
