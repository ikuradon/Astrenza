import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Home's window read (decision 0005, "Restore is an anchor plus a window read around it"): Home opens on the saved
/// post however many posts are above it, with the newest page above a scan row while the store holds posts between them
/// that no read loaded.
@MainActor
struct HomeWindowTests {
  /// One store of 1,750 notes, one per second from 1 to 1,750: the saved post at second 150 has 1,600 posts above it
  /// (the newest page, the 500 above the saved post and a span past the count's cap), and any other count above is
  /// the post that many below the newest.
  private static let world: HomeWindowWorld = {
    let world = HomeWindowWorld()
    world.notes(1...1_750)
    return world
  }()

  /// The post with `newer` posts above it, in the shared store.
  private func saved(below newer: Int, offset: Double = -12.5) -> (HomeSavedPosition, Event) {
    let second = Int64(1_750 - newer)
    let post = Self.world.store.events(matching: Filter(kinds: [1], since: second, until: second))[0]
    return (HomeSavedPosition(post: post.id, offset: offset, marker: HomeWindowWorld.order(post)), post)
  }

  /// The relaunch lands on the saved post at its saved offset, however many posts are above it; with more than 600
  /// (the newest page and the 500 above it) a scan row stands between them, counting the rest.
  @Test(arguments: [0, 1, 99, 100, 101, 499, 500, 501, 650, 1_200, 1_600])
  func theRelaunchLandsOnTheSavedPost(newer: Int) throws {
    let (position, post) = saved(below: newer)
    let source = try Self.world.open(saved: position)
    #expect(source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(post.id), offset: -12.5))
    #expect(source.index(of: HomeTimelineSource.rowID(post.id)) != nil)
    let scan = source.row(HomeTimelineSource.scanRowID)
    if newer > 600 {
      guard case .homeScan(let row) = scan?.content else {
        Issue.record("no scan row with \(newer) posts above")
        return
      }
      #expect(row.count == min(newer - 600, HomeStoreReads.countCap))
      #expect(source.rowIDs.firstIndex(of: HomeTimelineSource.scanRowID) == 100)
    } else {
      #expect(scan == nil)
    }
    #expect(try Self.world.windowProblems(source).isEmpty)
  }

  /// 700 posts in one second: whichever rank the saved post has, the relaunch lands on it (the pages tie by id).
  @Test(arguments: [0, 1, 99, 100, 101, 499, 500, 501, 600, 699])
  func theRelaunchLandsOnEveryRankOfOneSecond(rank: Int) throws {
    let world = HomeWindowWorld()
    let posts = world.notes(count: 700, at: 5_000)
    world.notes(1...300)
    let post = posts[rank]
    let position = HomeSavedPosition(post: post.id, offset: 0, marker: HomeWindowWorld.order(post))
    let source = try world.open(saved: position)
    #expect(source.pendingRestore?.rowID == HomeTimelineSource.rowID(post.id))
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// The badge counts the rows above the read marker and the span's posts newer than it: at relaunch, exactly the
  /// posts above the saved post (the `spanNotCounted` mutant leaves the span out).
  @Test(arguments: [(650, nil), (999, nil), (1_000, nil), (1_200, nil), (1_200, HomeTimelineMutant.spanNotCounted)])
  func rowsAndSpanCountTheTrueUnreadAtRelaunch(newer: Int, mutant: HomeTimelineMutant?) throws {
    let (position, _) = saved(below: newer)
    let source = try Self.world.open(saved: position, mutant: mutant)
    if mutant == nil {
      #expect(source.unreadCount == newer)
    } else {
      #expect(source.unreadCount == 600)
    }
  }

  /// The scan row shows every stored post behind it, not the unread ones: with the read marker inside the span, they
  /// differ (the `rowShowsUnread` mutant shows the unread).
  @Test(arguments: [nil, HomeTimelineMutant.rowShowsUnread])
  func theScanRowShowsTheSpansTotal(mutant: HomeTimelineMutant?) throws {
    let (position, _) = saved(below: 1_200)
    let marker = Self.world.store.events(matching: Filter(kinds: [1], since: 1_750 - 650, until: 1_750 - 650))[0]
    var markedInSpan = position
    markedInSpan.marker = HomeWindowWorld.order(marker)
    let source = try Self.world.open(saved: markedInSpan, mutant: mutant)
    guard case .homeScan(let row) = source.row(HomeTimelineSource.scanRowID)?.content else {
      Issue.record("no scan row")
      return
    }
    #expect(row.count == (mutant == nil ? 600 : 550))
    #expect(source.unreadCount == 100 + 550)
  }

  /// A span of only posts their authors deleted counts 0: the window is one stretch, never "Show 0 more posts".
  @Test func aSpanOfOnlyDeletedPostsMerges() throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...700)
    let gone = Array(all[100..<150])
    world.insert([world.deletion(of: gone, at: 800)])
    let saved = all[650]
    let source = try world.open(
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
    #expect(source.row(HomeTimelineSource.scanRowID) == nil)
    #expect(source.materializer.shape.span == nil)
    #expect(source.rowIDs.filter { source.post($0) != nil }.count == 700 - 50)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// Taps on the scan row load the span 100 posts at a time from the end each tap names, in order, until the row
  /// leaves in the batch that merges the stretches; every post shows once.
  @Test(arguments: [HomeLoadEnd.newer, .older])
  func scanTapsLoadTheSpanUntilTheRowLeaves(end: HomeLoadEnd) throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...1_050)
    let saved = all[850]
    let source = try world.open(
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    var time = 2.0
    for tap in 0..<4 {
      guard case .homeScan(let row) = source.row(HomeTimelineSource.scanRowID)?.content else {
        Issue.record("the row left after \(tap) taps")
        return
      }
      #expect(row.count == 250 - tap * 100)
      source.loadGap(HomeTimelineSource.scanRowID, end: end)
      source.tick(now: time)
      time += 1
      let batch = try #require(batches.last)
      #expect(batch.filledGaps.first == HomeTimelineSource.scanRowID)
      #expect(batch.end(of: HomeTimelineSource.scanRowID) == end)
      #expect(batch.insertedIDs.count == min(100, 250 - tap * 100))
      if tap == 2 {
        #expect(batch.removedIDs == [HomeTimelineSource.scanRowID])
        break
      }
    }
    let posts = source.rowIDs.compactMap { source.post($0) }.map(\.order)
    #expect(posts == all.prefix(950).map(HomeWindowWorld.order))
    #expect(source.row(HomeTimelineSource.scanRowID) == nil)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A scan page is cut at the span's far edge, where posts of one second straddle it, and at the near edge too: the
  /// newest page ends inside 40 posts of one second, and the 500 above the saved post end inside another 40. Every
  /// post shows once, in order, whichever end the taps load.
  @Test(arguments: [HomeLoadEnd.newer, .older])
  func aScanPageIsCutAtTheFarEdgeWithTies(end: HomeLoadEnd) throws {
    let world = HomeWindowWorld()
    let below = world.notes(1...600)
    let lower = world.notes(601...1_080)
    let lowerTie = world.notes(count: 40, at: 1_500)
    let middle = world.notes(1_501...1_700)
    let upperTie = world.notes(count: 40, at: 2_000)
    let top = world.notes(2_001...2_080)
    let all = top + upperTie + middle + lowerTie + lower + below
    let saved = below[0]
    let source = try world.open(
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)))
    // The newest page: `top` and the first 20 of `upperTie`; the 500 above the saved post: `lower` and the last 20 of
    // `lowerTie`; between them 20 + 200 + 20.
    #expect(source.materializer.shape.span?.total == 240)
    #expect(source.materializer.shape.top.lower == HomeWindowWorld.order(upperTie[19]))
    #expect(source.materializer.shape.lower?.upper == HomeWindowWorld.order(lowerTie[20]))
    for tap in 0..<3 {
      source.loadGap(HomeTimelineSource.scanRowID, end: end)
      source.tick(now: 2 + Double(tap))
    }
    let posts = source.rowIDs.compactMap { source.post($0) }.map(\.order)
    #expect(posts == all.prefix(840 + 100).map(HomeWindowWorld.order))
    #expect(source.row(HomeTimelineSource.scanRowID) == nil)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A page of posts their authors deleted moves the read cursor past them: the next tap reads the next page (the
  /// `cursorFollowsAccepted` mutant reads the same page again, and the row never leaves).
  @Test(arguments: [nil, HomeTimelineMutant.cursorFollowsAccepted])
  func aPageOfDeletedPostsAdvancesTheScan(mutant: HomeTimelineMutant?) throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...900)
    let saved = all[800]
    // The span is 800...601; its newest 100 posts are gone.
    world.insert([world.deletion(of: Array(all[100..<200]), at: 1_000)])
    let source = try world.open(
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)), mutant: mutant)
    #expect(source.materializer.shape.span?.total == 100)
    source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
    source.tick(now: 2)
    source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
    source.tick(now: 3)
    if mutant == nil {
      #expect(source.row(HomeTimelineSource.scanRowID) == nil)
      #expect(source.rowIDs.compactMap { source.post($0) }.count == 800)
      #expect(try world.windowProblems(source).isEmpty)
    } else {
      #expect(source.row(HomeTimelineSource.scanRowID) != nil)
    }
  }
}
