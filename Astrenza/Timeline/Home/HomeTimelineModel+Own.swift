import NostrKit
import Observation
import Sync
import SyncCore
import TimelineSources

// MARK: - Posts that are not Home's

/// The second sync of a timeline with posts of its own (docs/spec.md, "Timelines"), for one run of its model.
@MainActor @Observable
final class OwnTimelineRun {
  @ObservationIgnored let sync: any OwnTimelineSync
  private(set) var state = SyncState()
  /// How often the people it shows changed since the run began.
  @ObservationIgnored private(set) var swaps = 0
  @ObservationIgnored private var states: Task<Void, Never>?

  init(_ sync: any OwnTimelineSync) { self.sync = sync }

  /// Returns once it is known whom it shows, and tells `swapped` of every change from then on. `looking`: relays are
  /// asked for that first, which may take any time. False: the sync ended first, or the task was cancelled.
  func follow(looking: @MainActor () -> Void, swapped: @escaping @MainActor () -> Void) async -> Bool {
    var states = await sync.states().makeAsyncIterator()
    while let state = await states.next() {
      guard state.discovery.phase == .finished else {
        looking()
        continue
      }
      let known = state.discovery.followsChanges
      self.states = Task { [weak self, sync] in
        for await state in await sync.states() {
          guard let self else { return }
          self.state = state
          let changes = state.discovery.followsChanges - known
          guard changes != swaps else { continue }
          swaps = changes
          swapped()
        }
      }
      return !Task.isCancelled
    }
    return false
  }

  func end() async {
    states?.cancel()
    await sync.close()
  }
}

extension HomeTimelineModel {
  /// How often the people the timeline shows changed: those the account follows, or those of the person whose Home it is.
  var followsSwaps: Int { own?.swaps ?? session.followsSwaps }

  /// A timeline with posts of its own gets a sync for them while it is shown, which the run that asked closes
  /// (`close(_:)`). `nil`: it has none, or there is nothing to show, since the run was cancelled or its sync ended.
  func openPosts(swapped: @escaping @MainActor () -> Void) async -> OwnTimelineRun? {
    guard let timeline, let subject = timeline.subject else {
      session.followsSwapped = swapped
      return nil
    }
    session.followsSwapped = nil
    if case .home = subject { looksForPeople = source == nil }
    defer { looksForPeople = false }
    // The sync says what is missing down to where the list stands now.
    await savePositionNow()
    guard let sync = await session.open(subject, of: timeline) else { return nil }
    let run = OwnTimelineRun(sync)
    own = run
    guard await run.follow(looking: session.homeFirst.end, swapped: swapped) else {
      await close(run)
      return nil
    }
    return run
  }

  /// Its streams and pages end before another timeline's begin. Only this run's: one that was cancelled may end after
  /// the next one opened its own.
  func close(_ run: OwnTimelineRun?) async {
    if own === run { own = nil }
    await run?.end()
  }
}

extension UserTimeline {
  /// Whom or what its posts are of, as a profile's or a hashtag's own list has it.
  var listSubject: PostListSubject? {
    switch subject {
    case .home(let person): .author(person)
    case .hashtag(let hashtag): .hashtag(hashtag)
    case nil: nil
    }
  }
}
