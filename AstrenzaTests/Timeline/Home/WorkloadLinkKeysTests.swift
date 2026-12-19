import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// What the home workload counts as a link card's growth (`WorkloadLinkKeys`): a declared change of a post's link card,
/// never another declared change of the same tick (a media box's size, a repost's target).
@MainActor
struct WorkloadLinkKeysTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let carol = Fix.key(3)

  @Test func onlyALinkCardsChangeIsALinkGrowth() throws {
    let page = "https://news.example.com/story"
    let photo = "https://media.example.com/wide.jpg"
    let target = Fix.event(carol, 50)
    let posts = [
      Fix.event(alice, 100, content: "read \(page)"), Fix.event(alice, 99, content: photo),
      Fix.event(alice, 98, kind: 6, tags: [["e", target.id.hex], ["p", carol.hex]]),
    ]
    let source = HomeTimelineSource(authors: [alice])
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    source.start(posts, cut: false)
    var time = 1_000.0
    var keys = WorkloadLinkKeys()
    func tick() -> Set<TimelineRowID> {
      time += 1.0 / 60
      batches = []
      source.tick(now: time)
      return batches.reduce(into: []) { $0.formUnion(keys.changed(in: $1) { source.post($0) }) }
    }
    _ = tick()
    let wide = try #require(PictureSize(width: 1600, height: 900))
    source.receive(resolved: [.preview(page, LinkPreview(title: "T", image: nil)), .pictureSize(photo, wide)])
    source.receive([target])
    let links = tick()
    let ids = posts.map { HomeTimelineSource.rowID($0.id) }
    // All three rows declared a change; only the first one's link card changed.
    #expect(Set(batches.flatMap(\.heightChanges.keys)) == Set(ids))
    #expect(links == [ids[0]])
  }
}
