import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

private typealias Fix = HomeFixtures
private let alice = Fix.key(1)
private let bob = Fix.key(2)

/// What a timeline tells its resolvers while the list moves (decision 0002, "Scheduling").
@MainActor
struct HomeResolverMotionTests {
  private final class Feed: HomeResolverFeed {
    var inputs: [ResolveScheduler.Input] = []
    func send(_ input: ResolveScheduler.Input) { inputs.append(input) }
    func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) { inputs.append(input) }
  }

  /// The rows the list names go out under a finger and in a glide too, and once more when it rests, for what waited.
  @Test func theRowsWantedAreSentWhileTheListMoves() {
    let (first, second) = (Fix.event(alice, 200), Fix.event(bob, 100))
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = SourceBatchRecorder()
    source.start([first, second], cut: false)
    recorder.tick(source)
    let hold = FakeHold()
    hold.window = TimelineResolveWindow(visible: [HomeTimelineSource.rowID(first.id)], ahead: [])
    source.growthHold = hold
    let feed = Feed()
    source.resolverFeed = feed
    recorder.tick(source)

    (feed.inputs, hold.tracking) = ([], true)
    recorder.tick(source)
    #expect(feed.inputs == [.moving(true), .window(visible: [.profile(alice)], ahead: [])])

    (feed.inputs, hold.tracking, hold.decelerating) = ([], false, true)
    let landing = ResolveScheduler.Input.window(visible: [.profile(bob)], ahead: [])
    hold.window = TimelineResolveWindow(visible: [HomeTimelineSource.rowID(second.id)], ahead: [])
    recorder.tick(source)
    recorder.tick(source)
    #expect(feed.inputs == [landing])

    (feed.inputs, hold.decelerating) = ([], false)
    recorder.tick(source)
    #expect(feed.inputs == [.moving(false), landing])
  }
}
