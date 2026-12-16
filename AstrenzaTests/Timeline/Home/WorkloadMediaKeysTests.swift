import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// What the home and profile workloads count as a media box's growth (`WorkloadMediaKeys`): a declared media key change
/// that changes the frame's height. A single picture without `imeta dim` that learns a size at most the cap's aspect
/// keeps the cap height and changes only its box's width: the timeline declares it, the workloads count no growth.
@MainActor
struct WorkloadMediaKeysTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)

  @Test func aWidthOnlyChangeIsDeclaredButNoGrowth() throws {
    let square = "https://media.example.com/square.jpg"
    let wide = "https://media.example.com/wide.jpg"
    let narrow = "https://media.example.com/narrow.jpg"
    let posts = [square, wide, narrow].enumerated().map { Fix.event(alice, 100 - Int64($0), content: $1) }
    let source = HomeTimelineSource(authors: [alice])
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    source.start(posts, cut: false)
    var time = 1_000.0
    var keys = WorkloadMediaKeys()
    func tick() -> WorkloadMediaKeys.Changes {
      time += 1.0 / 60
      batches = []
      source.tick(now: time)
      var all = WorkloadMediaKeys.Changes()
      for batch in batches {
        let changes = keys.changed(in: batch) { source.post($0) }
        all.grown.formUnion(changes.grown)
        all.widthOnly.formUnion(changes.widthOnly)
      }
      return all
    }
    _ = tick()
    func size(_ width: Int, _ height: Int) throws -> PictureSize {
      try #require(PictureSize(width: width, height: height))
    }
    source.receive(resolved: [
      .pictureSize(square, try size(400, 400)), .pictureSize(wide, try size(1600, 900)),
      .pictureSize(narrow, try size(1100, 1000)),
    ])
    let changes = tick()
    let ids = posts.map { HomeTimelineSource.rowID($0.id) }
    let declared = Set(batches.flatMap(\.heightChanges.keys))
    // All three keys changed and were declared; only the wide picture's frame grew.
    #expect(declared == Set(ids))
    #expect(changes.grown == [ids[1]])
    #expect(changes.widthOnly == [ids[0], ids[2]])
  }
}
