import Foundation
import NostrKit
import Observation

/// The Home tab's timeline for the session's home sync (decision 0002, M2b-6b): `run()` builds a `HomeTimelineSource`
/// for the sync running now, feeds it the first page and then every batch the store inserts, with the context
/// `HomeFeed` reads off the main actor, and returns when the task is cancelled (a restart starts another home sync,
/// and the view runs it again: `AccountSession.homeStarts`). Pull-to-refresh runs the resume of the sync the run lists
/// (a restart may have stopped it) and ends once the batches it stored reached the source: the sync marks their end in the feed with an empty batch
/// (`AccountSync.storedEvents()`), and the batches before it were handed to the source first, in order.
@MainActor @Observable
final class HomeTimelineModel {
  /// `nil` until the first page is read.
  private(set) var source: HomeTimelineSource?
  /// Set when the store could not be read: the timeline shows what it has, and Home says so.
  private(set) var problem: String?
  @ObservationIgnored private let session: AccountSession
  /// Home is on screen: the source applies its changes once per display frame only then.
  @ObservationIgnored private var visible = false

  static let readProblem = "The timeline could not read this device's store. Relaunch the app to try again."

  init(session: AccountSession) {
    self.session = session
  }

  func run() async {
    source?.stop()
    source = nil
    problem = nil
    let inputs: HomeTimelineInputs
    do {
      guard let read = try await session.timelineInputs() else { return }
      inputs = read
    } catch {
      problem = Self.readProblem
      return
    }
    let feed = HomeFeed(store: inputs.store, authors: inputs.authors)
    let page: HomeStorePage
    do {
      page = try await feed.firstPage()
    } catch {
      problem = Self.readProblem
      page = HomeStorePage(events: [], context: [], cut: false)
    }
    guard !Task.isCancelled else { return }
    let source = HomeTimelineSource(authors: Set(inputs.authors))
    // A pull refreshes the sync this feed lists, and waits for its mark in this feed.
    let marks = HomeFeedMarks()
    source.refreshAction = { [sync = inputs.sync] in
      let read = marks.read
      await sync.refresh()
      await marks.wait(pastMark: read)
    }
    source.start(page.events, context: page.context, cut: page.cut)
    self.source = source
    if visible { source.start() }
    defer { marks.end() }
    for await batch in inputs.events {
      if batch.isEmpty {
        marks.markRead()
        continue
      }
      let context: [Event]
      do {
        context = try await feed.context(for: batch)
      } catch {
        problem = Self.readProblem
        context = []
      }
      source.receive(batch, context: context)
    }
    source.stop()
  }

  func appeared() {
    visible = true
    source?.start()
  }

  func disappeared() {
    visible = false
    source?.stop()
  }
}

/// The refresh marks one run of `HomeTimelineModel` read from its feed (every batch before one was handed to the
/// source), and the refreshes waiting for the next one. Per run: a cancelled run that is still reading a batch's
/// context when the next run starts ends only its own feed.
@MainActor
private final class HomeFeedMarks {
  private(set) var read = 0
  private var waiters: [(after: Int, continuation: CheckedContinuation<Void, Never>)] = []
  /// The feed ended (the run was cancelled or the sync stopped): no mark comes any more.
  private var ended = false

  /// Returns once the feed read a mark after the first `marks` (or ended).
  func wait(pastMark marks: Int) async {
    guard !ended, read <= marks else { return }
    await withCheckedContinuation { waiters.append((marks, $0)) }
  }

  func markRead() {
    read += 1
    let ready = waiters.filter { read > $0.after }
    waiters.removeAll { read > $0.after }
    for waiter in ready { waiter.continuation.resume() }
  }

  func end() {
    ended = true
    let released = waiters
    waiters = []
    for waiter in released { waiter.continuation.resume() }
  }
}
