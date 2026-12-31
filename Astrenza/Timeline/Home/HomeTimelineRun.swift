import Foundation
import NostrKit
import ResolverCore
import Resolvers
import TimelineSources

/// The timeline one run of `HomeTimelineModel` shows: its source and what feeds it (the store's batches, the sync's
/// gaps, the resolvers), until a newer run's timeline replaces it. It keeps working while a rebuild waits and builds
/// (decision 0002, "Launch from the stored discovery snapshot"): the unread pill and gap rows go on until the
/// replacement shows.
@MainActor
final class HomeShownRun {
  let source: HomeTimelineSource
  let feed: HomeFeed
  let marks: HomeFeedMarks
  /// The follows swaps (`HomeTimelineModel.followsSwaps`) its people include.
  let swaps: Int
  /// The sync it shows: a rebuild keeps it, a restart replaces it.
  let sync: any TimelinePosts
  /// Reads the store's batches into the source.
  var feeding: Task<Void, Never>?
  /// The gap rows and mobile data mode follow the sync's states.
  var gaps: Task<Void, Never>?
  var resolved: ResolversFeed?
  /// The store's batches ended (the sync stopped): nothing more comes, and the run that showed it returns.
  var feedEnded = false
  private var feedingEnded = false
  /// Someone's Home as their follow list was not found yet: it holds their own posts only.
  var lacksFollowList = false

  init(source: HomeTimelineSource, feed: HomeFeed, marks: HomeFeedMarks, swaps: Int, sync: any TimelinePosts) {
    self.source = source
    self.feed = feed
    self.marks = marks
    self.swaps = swaps
    self.sync = sync
  }

  /// Nothing more reaches the source (a restart's, the closed account's or the ended sync): the list stays as it is.
  func endFeeding() {
    guard !feedingEnded else { return }
    feedingEnded = true
    feeding?.cancel()
    marks.end()
    gaps?.cancel()
    resolved?.end()
  }

  /// A newer run's timeline replaced it: the feed ends and the list stops.
  func end() {
    endFeeding()
    source.stop()
  }
}

/// The refresh marks one run of `HomeTimelineModel` read from its feed (every batch before one was handed to the
/// source), by number (`StoredEvents`), and the requests waiting for theirs. Per run: a cancelled run that is still
/// reading a batch's context when the next run starts ends only its own feed.
@MainActor
final class HomeFeedMarks {
  /// The number of the last mark read: the feed lists the marks after `before`.
  private(set) var read: Int
  private var waiters: [(mark: Int, continuation: CheckedContinuation<Void, Never>)] = []
  /// The requests waiting for their mark now.
  var waitingCount: Int { waiters.count }
  /// The feed ended (the run was cancelled or the sync stopped): no mark comes any more.
  private var ended = false

  init(before: Int) {
    read = before
  }

  /// Returns once the feed read mark `mark` (or ended).
  func wait(for mark: Int) async {
    guard !ended, read < mark else { return }
    await withCheckedContinuation { waiters.append((mark, $0)) }
  }

  func markRead() {
    read += 1
    let ready = waiters.filter { read >= $0.mark }
    waiters.removeAll { read >= $0.mark }
    for waiter in ready { waiter.continuation.resume() }
  }

  func end() {
    ended = true
    let released = waiters
    waiters = []
    for waiter in released { waiter.continuation.resume() }
  }
}

/// Sends a home timeline's inputs to its resolvers in the order the source made them (one task forwards them), and
/// ends them with the run.
@MainActor
final class ResolversFeed: HomeResolverFeed {
  private let resolvers: Resolvers
  /// What goes with a window: the hints of its cards' notes, and the pictures nobody said enough of.
  private struct Window {
    let noteHints: [PostName: NoteHints]
    let unknownPictures: [String]
  }

  private let continuation: AsyncStream<(ResolveScheduler.Input, Window?)>.Continuation
  private let forwarding: Task<Void, Never>
  /// Reads the resolvers' results into the source.
  var results: Task<Void, Never>?

  init(_ resolvers: Resolvers) {
    self.resolvers = resolvers
    let (stream, continuation) = AsyncStream.makeStream(of: (ResolveScheduler.Input, Window?).self)
    self.continuation = continuation
    forwarding = Task {
      for await (input, window) in stream {
        if let window {
          await resolvers.send(input, noteHints: window.noteHints, unknownPictures: window.unknownPictures)
        } else {
          await resolvers.send(input)
        }
      }
    }
  }

  func send(_ input: ResolveScheduler.Input) {
    continuation.yield((input, nil))
  }

  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints]) {
    send(input, noteHints: noteHints, unknownPictures: [])
  }

  func send(_ input: ResolveScheduler.Input, noteHints: [PostName: NoteHints], unknownPictures: [String]) {
    continuation.yield((input, Window(noteHints: noteHints, unknownPictures: unknownPictures)))
  }

  /// The run ended: no input goes out any more, and every job ends.
  func end() {
    continuation.finish()
    results?.cancel()
    forwarding.cancel()
    Task { [resolvers] in await resolvers.stop() }
  }
}
