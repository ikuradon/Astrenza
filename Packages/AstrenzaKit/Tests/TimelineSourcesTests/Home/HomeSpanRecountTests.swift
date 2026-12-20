import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// The span's counts are read again after every change to the span (decision 0005, "Reads while the sync stores"),
/// and an answer read before the span changed again is dropped: the change asks again, and only the answer to that
/// read decides. A count of 0 read before a post was stored in the span must not merge the stretches over that post.
@MainActor
struct HomeSpanRecountTests {
  /// The window of 1...701 at the saved post 100: the newest page 701...602, the span of one post (601), the lower
  /// stretch 600...1. The span's post is deleted and its count read (0); the answer is held back while, when
  /// `arrivalBetween`, another post is stored in the span and delivered. The held answer is then given, and every later
  /// read is answered from the store: every stored post is in one place, and the stretches merge only when the span
  /// is empty. The `staleSpanCount` mutant takes the held answer, merging the stretches over the new post.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.staleSpanCount])
  func aCountReadBeforeTheSpanChangedIsDropped(arrivalBetween: Bool, mutant: HomeTimelineMutant?) throws {
    let world = HomeWindowWorld()
    let all = world.notes(1...701)
    let saved = all[601]
    let source = try world.open(
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)), mutant: mutant)
    #expect(source.materializer.shape.span?.total == 1)
    var requests: [HomeSpanCountRequest] = []
    source.spanCountsRequested = { requests.append($0) }
    let deletion = world.deletion(of: [all[100]], at: 800)
    world.insert([deletion])
    try world.deliver([deletion], to: source)
    source.tick(now: 2)
    let first = try #require(requests.first)
    #expect(requests.count == 1)
    let zero = try HomeStoreReads.spanCounts(world.store, authors: world.authors, request: first)
    #expect(zero.total == 0)

    let post = HomeWindowWorld.alice.sign(createdAt: 601, kind: 1, content: "arrived in the span")
    if arrivalBetween {
      world.insert([post])
      try world.deliver([post], to: source)
    }
    source.spanCounted(zero, for: first)
    source.tick(now: 3)
    source.tick(now: 4)
    var answered = 1
    while answered < requests.count {
      let request = requests[answered]
      answered += 1
      let counts = try HomeStoreReads.spanCounts(world.store, authors: world.authors, request: request)
      source.spanCounted(counts, for: request)
      source.tick(now: 4 + Double(answered))
    }

    let problems = try world.windowProblems(source)
    if mutant != nil, arrivalBetween {
      #expect(!problems.isEmpty, "the mutant lost nothing")
      return
    }
    #expect(problems.isEmpty, "\(problems)")
    if arrivalBetween {
      #expect(source.materializer.shape.span?.total == 1)
      #expect(source.row(HomeTimelineSource.scanRowID) != nil)
    } else {
      #expect(source.materializer.shape.span == nil)
      #expect(source.row(HomeTimelineSource.scanRowID) == nil)
    }
  }
}
