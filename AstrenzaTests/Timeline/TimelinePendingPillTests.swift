import Testing

@testable import Astrenza
@testable import TimelineSources

/// The new and waiting posts pill's text and avatars (owner's M2b-0u look): "N new", "· N waiting" while R11
/// changes wait, and up to three authors of the new posts, newest first.
@MainActor
struct TimelinePendingPillTests {
  @Test func title() {
    #expect(TimelinePendingPill.title(newCount: 3, waitingCount: 0) == "3 new")
    #expect(TimelinePendingPill.title(newCount: 3, waitingCount: 2) == "3 new · 2 waiting")
    #expect(TimelinePendingPill.title(newCount: 0, waitingCount: 2) == "2 waiting")
    #expect(TimelinePendingPill.title(newCount: 0, waitingCount: 0).isEmpty)
  }

  /// The authors of the inserted posts, newest first, each once, at most three; acknowledging clears them.
  @Test func newPostAuthors() throws {
    let store = TimelineStore(seed: 5, eventCount: 200, timeScale: 1, resolvesEnabled: false)
    store.enqueue(.insertAtTop(count: 2))
    store.tick(now: store.currentTime + 0.016)
    let first = store.rows.prefix(2).compactMap { store.event($0.id)?.author.id }
    #expect(store.newPostAuthors == Array(Self.unique(first).prefix(3)))
    store.enqueue(.insertAtTop(count: 4))
    store.tick(now: store.currentTime + 0.016)
    let all = store.rows.prefix(6).compactMap { store.event($0.id)?.author.id }
    #expect(store.newPostAuthors == Array(Self.unique(all).prefix(3)))
    #expect(store.newPostsCount == 6)
    store.acknowledgeNewPosts()
    #expect(store.newPostAuthors.isEmpty && store.newPostsCount == 0)
  }

  static func unique(_ authors: [Int]) -> [TimelineAuthorIdentity] {
    var seen = Set<Int>()
    return authors.filter { seen.insert($0).inserted }.map(TimelineAuthorIdentity.synthetic)
  }
}
