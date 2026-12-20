import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// A span below a top stretch whose posts were all deleted (decision 0002, "Rows"): the read cursors bound the span,
/// not the accepted posts, so a post stored there is the span's whenever it arrives.
@MainActor
struct HomeWindowEmptyTopTests {
  /// When the batch is stored and delivered: before the window's counts are read (delivered after it opened), after
  /// it opened, or while a scan read from either end is out (delivered before the read, which then returns it).
  enum EmptyTopArrival: CaseIterable {
    case storedBeforeTheCounts
    case storedAfterOpening
    case storedDuringANewerScan
    case storedDuringAnOlderScan
  }

  /// The newest page's posts all deleted, so no post of the top stretch is accepted: the window of 1...730 at the
  /// saved post 100 has the top stretch 730...631 (read, every post deleted), the span 630...601 and the lower stretch
  /// 600...1. A post stored in the span is the span's, not a top insert (it is newer than every accepted post, which
  /// all lie below the span): the read cursors bound the span, not the accepted posts. It gets no row and the span's
  /// count is read again, whenever it arrives; every stored post is in one place. The `topClassifiedFirst` mutant
  /// classifies a post newer than every accepted one as a top insert first.
  @Test(arguments: EmptyTopArrival.allCases, [nil, HomeTimelineMutant.topClassifiedFirst])
  func aSpanPostBelowAnEmptyTopStretchIsTheSpans(arrival: EmptyTopArrival, mutant: HomeTimelineMutant?) throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...730)
    world.insert([world.deletion(of: Array(all[..<100]), at: 800)])
    let saved = all[630]
    let position = HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved))
    let post = HomeWindowWorld.alice.sign(createdAt: 615, kind: 1, content: "arrived in the span")
    let source: HomeTimelineSource
    switch arrival {
    case .storedBeforeTheCounts:
      let scripted = HomeWindowArrivalTests.ScriptedStore(base: world.store, trigger: 4, batch: [post])
      let (window, restore) = try HomeStoreReads.restoringWindow(scripted, authors: world.authors, saved: position)
      world.store = scripted.base
      source = HomeTimelineSource(authors: Set(world.authors), mutant: mutant)
      world.watch(source, mutant: mutant)
      world.answer(source)
      source.start(window)
      if let restore { source.restore(restore) }
      source.tick(now: 1)
      #expect(source.materializer.shape.top.lower?.createdAt == 631)
      #expect(source.materializer.shape.span?.total == 31)
      try world.deliver([post], to: source)
    case .storedAfterOpening:
      source = try world.open(saved: position, mutant: mutant)
      world.insert([post])
      try world.deliver([post], to: source)
    case .storedDuringANewerScan, .storedDuringAnOlderScan:
      source = try world.open(saved: position, mutant: mutant, answers: false)
      world.answer(source)
      var request: HomeScanRequest?
      source.scanLoadRequested = { request = $0 }
      source.loadGap(HomeTimelineSource.scanRowID, end: arrival == .storedDuringANewerScan ? .newer : .older)
      world.insert([post])
      try world.deliver([post], to: source)
      source.tick(now: 2)
      source.scanLoaded(try HomeStoreReads.scan(world.store, authors: world.authors, request: try #require(request)))
    }
    source.tick(now: 3)
    source.tick(now: 4)
    let problems = try world.windowProblems(source)
    if mutant == nil {
      #expect(problems.isEmpty, "\(arrival): \(problems)")
      #expect(source.rowIDs.filter { $0 == HomeTimelineSource.rowID(post.id) }.count <= 1)
    } else if arrival != .storedDuringANewerScan && arrival != .storedDuringAnOlderScan {
      #expect(!problems.isEmpty, "the mutant lost or doubled nothing")
    }
  }
}
