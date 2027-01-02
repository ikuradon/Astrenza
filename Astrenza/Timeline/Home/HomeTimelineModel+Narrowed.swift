import HomeTimeline
import Observation
import RelayCore
import SyncCore
import TimelineSources

// MARK: - Fewer posts for a moment

/// Home, or the timeline in its place, and where a list with fewer of its posts begins (docs/spec.md, "Timelines"), or
/// Home once more around a moment ("Posts around a moment"). That list is an ordinary timeline of the same posts, read
/// from the same store over the same sync. Its place is kept as long as it is open and nowhere else, so nothing of the
/// list behind it changes.
@MainActor
struct HomeNarrowedFrom {
  let list: HomeTimelineModel
  let place: MemoryHomePosition
  /// Where it begins while `place` has nothing.
  var moment: Int64?

  /// Of the one sync both have; `nil`: one of them has posts of its own, over another.
  func gaps(for timeline: UserTimeline?) -> HomeGapsOnScreen? {
    list.timeline?.subject == timeline?.subject ? list.gapsOnScreen : nil
  }
}

extension HomeTimelineModel {
  /// What this list can be narrowed to: nothing when it is of one sort already, and no reposts where it has none (a
  /// hashtag's, a filter without them).
  var narrowings: [HomeCondition.Sort] {
    guard timeline?.condition.map({ $0.sort == .everything }) ?? true else { return [] }
    let hasReposts = timeline?.subject?.asked?.kinds?.contains(6) ?? true
    return HomeCondition.Sort.allCases.filter { $0 != .everything && ($0 != .reposts || hasReposts) }
  }

  /// A list of these of its posts, which begins at the post being read in `reading`.
  func narrowed(to sort: HomeCondition.Sort, reading: HomeTimelineModel) -> HomeTimelineModel {
    var condition = timeline?.condition ?? HomeCondition()
    condition.sort = sort
    let contents = timeline?.subject.map { UserTimeline.Contents.own($0, condition) } ?? .home(condition)
    return HomeTimelineModel(
      session: session, timeline: UserTimeline(contents),
      narrowedFrom: HomeNarrowedFrom(list: self, place: MemoryHomePosition(reading.source?.savedPosition)))
  }

  /// Home as it was at `second`, whichever timeline is in the Home tab.
  func home(around second: Int64) -> HomeTimelineModel {
    HomeTimelineModel(
      session: session, narrowedFrom: HomeNarrowedFrom(list: self, place: MemoryHomePosition(), moment: second))
  }

  /// A run beside the one of `list`, which goes on behind it. The posts of a timeline that has its own come over the
  /// sync that one opened, and after a restart over the next one it opens.
  func run(over list: HomeTimelineModel) async {
    guard timeline?.subject != nil else { return await runList() }
    var running: Task<Void, Never>?
    for await opened in Observations({ list.openedPosts }) where opened !== own {
      running?.cancel()
      await running?.value
      own = opened
      running = opened.map { _ in Task { await runList() } }
    }
    running?.cancel()
    await running?.value
    own = nil
  }

  /// The sync of its own posts, once it is known whose they are.
  private var openedPosts: OwnTimelineRun? {
    own.flatMap { $0.state.discovery.phase == .finished ? $0 : nil }
  }
}

/// The gap rows on screen of a timeline and of the lists narrowed from it, which one sync leaves to the user: one of
/// them can come on screen before the other left it. Each report waits for the one before, so the sync hears them in
/// order.
@MainActor
final class HomeGapsOnScreen {
  private var ranges: [ObjectIdentifier: [ClosedRange<Int64>]] = [:]
  private var last: Task<Void, Never>?

  func are(_ ranges: [ClosedRange<Int64>], in list: HomeTimelineModel, of sync: any TimelinePosts) {
    self.ranges[ObjectIdentifier(list)] = ranges.isEmpty ? nil : ranges
    let all = self.ranges.values.flatMap(\.self).sorted { $0.lowerBound < $1.lowerBound }
    last = Task { [last] in
      await last?.value
      await sync.setGapsOnScreen(all)
    }
  }
}

/// What is pushed over the Home tab while it shows fewer posts: the list and, when another of its narrowings is chosen,
/// the next one in its place.
@MainActor @Observable
final class NarrowedTimeline {
  let home: HomeTimelineModel
  private(set) var sort: HomeCondition.Sort
  private(set) var model: HomeTimelineModel
  @ObservationIgnored private var running: Task<Void, Never>?

  init(_ home: HomeTimelineModel, to sort: HomeCondition.Sort) {
    (self.home, self.sort) = (home, sort)
    model = home.narrowed(to: sort, reading: home)
  }

  func narrow(to sort: HomeCondition.Sort) {
    guard sort != self.sort else { return }
    let next = home.narrowed(to: sort, reading: model)
    model.isReplaced(by: next)
    (self.sort, model) = (sort, next)
    running?.cancel()
  }

  /// Runs the list shown, and the next one when another is chosen, until the task is cancelled.
  func run() async {
    var shown: HomeTimelineModel?
    while !Task.isCancelled, shown !== model {
      let model = model
      shown = model
      let run = Task { await model.run() }
      running = run
      await withTaskCancellationHandler {
        await run.value
      } onCancel: {
        run.cancel()
      }
    }
  }
}
