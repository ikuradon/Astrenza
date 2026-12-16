import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import TimelineSources
import TimelineSpikeKit

// MARK: Queries
extension ProfileTimelineModel {
  /// A load a query runs for: the end row stands for the newest and the older ones, a gap row for its own.
  enum Load: Hashable {
    case newest
    case older
    case gap(TimelineRowID)
  }

  /// Runs `spec` and returns how it ended once it did; `nil` when the task was cancelled or the stream ended first.
  /// What it brings reaches the lists as the store's batches (`show`): the stream's own batches are not read.
  func ended(_ spec: QuerySpec, on sync: any AccountSync) async -> QueryEnd? {
    for await update in await sync.query(spec, readsLocal: false) {
      if case .ended(let end) = update { return end }
    }
    return nil
  }

  /// The author's newest posts. A list that shows no post takes what it brings as the end row's fill.
  func runNewest() async {
    guard beginNewest() else { return }
    await finishNewest()
  }

  /// Marks the newest query running; `false` when one runs already.
  func beginNewest() -> Bool {
    guard sync != nil, !newestRunning else { return false }
    newestRunning = true
    for list in lists { list.beginEndFill() }
    updateEnd()
    return true
  }

  /// Runs the newest query begun and handles its end; one asked again meanwhile runs after it.
  func finishNewest() async {
    guard let sync else {
      newestRunning = false
      return
    }
    let end = await ended(Self.postsSpec(author), on: sync)
    newestRunning = false
    guard let end, self.sync === sync else { return }
    await handle(end, of: .newest)
    if newestAgain {
      newestAgain = false
      await runNewest()
    }
  }

  /// The author's lists. When the relay list they store names other write relays than before, the newest posts are
  /// asked again: the relays covered already page only their newest page.
  func runLists() async {
    guard let sync, let feed, await ended(Self.listsSpec(author), on: sync) != nil, self.feed === feed else { return }
    let relays = QueryPlanner.writeRelays(of: author, lists: (try? await feed.lists()) ?? [])
    guard relays != writeRelays, self.feed === feed else { return }
    writeRelays = relays
    if newestRunning {
      newestAgain = true
    } else {
      await runNewest()
    }
  }

  /// The posts older than the oldest one shown (below the floor when none shows). The stored posts it brings show as
  /// they arrive, not only once every relay answered: those below the oldest shown post append above the end row, and
  /// one between shown posts (a later relay's) is a late insert (R11).
  func runOlder() async {
    guard let sync, !olderRunning else { return }
    let until = oldestShown ?? coverage.floor
    (olderRunning, olderUntil) = (true, until)
    updateEnd()
    let end = await ended(Self.postsSpec(author, until: until), on: sync)
    guard let end, self.sync === sync else {
      (olderRunning, olderUntil) = (false, nil)
      return
    }
    await handle(end, of: .older)
  }

  /// A gap row's tap: its range.
  func loadGap(_ id: TimelineRowID, _ range: ClosedRange<Int64>) {
    guard let sync else { return }
    Task {
      let spec = Self.postsSpec(author, since: range.lowerBound, until: range.upperBound)
      guard let end = await ended(spec, on: sync), self.sync === sync else { return }
      await handle(end, of: .gap(id))
    }
  }

  /// A query ended: handled after every end before it, so each reads the coverage the one before left.
  func handle(_ end: QueryEnd, of load: Load) async {
    endsReceived += 1
    let previous = refreshing
    let task = Task { @MainActor in
      await previous?.value
      await self.apply(end, of: load)
    }
    refreshing = task
    await task.value
  }

  /// Reads the coverage again: the posts it newly proves below the floor append (and while the end row fills an empty
  /// list, every post its load stored, so none it brought is left for a batch that arrives after the fill ended),
  /// the gap rows follow, and the end row or the gap row shows how the load ended.
  func apply(_ end: QueryEnd, of load: Load) async {
    guard let sync, let feed else { return }
    let change = coverage.take(await sync.queryCoverage(Self.postsSpec(author)))
    let failure = ProfileCoverage.failure(end, grew: change.grew)
    let fills = load == .newest && lists.contains { $0.profile?.endFill != nil }
    if fills {
      await receiveStored(since: coverage.shownFrom, until: nil, from: feed)
    } else if let proven = change.proven {
      await receiveStored(since: proven.lowerBound, until: proven.upperBound, from: feed)
    }
    guard self.feed === feed else { return }
    endsHandled += 1
    finish(load, end: end, failure: failure)
  }

  /// The stored posts of a stretch, to both lists.
  private func receiveStored(since: Int64?, until: Int64?, from feed: ProfileFeed) async {
    do {
      let page = try await feed.posts(since: since, until: until)
      guard self.feed === feed else { return }
      for list in lists { list.receive(page.events, context: page.context) }
    } catch {
      problem = Self.readProblem
    }
  }

  /// How a load ended, on the row it ran for; then the gap rows and the end row. While an older query runs, another
  /// load's end adds no gap row at or below the second that query asks from: the posts it brought show before it
  /// claims their stretch, and that stretch is still loading, not a hole. A gap row shown before the older query lies
  /// above that second unless the oldest shown post sits in a hole above the floor: that row leaves like a late removal
  /// (R11), and the older query's own end, which filters nothing, shows it again.
  private func finish(_ load: Load, end: QueryEnd, failure: String?) {
    var gaps = coverage.gaps(shown: replies?.materializer.order.map(\.createdAt) ?? [])
    if load != .older, let olderUntil { gaps.removeAll { $0.lowerBound <= olderUntil } }
    switch load {
    case .newest:
      if failure == nil { newestAnswered = true }
      (self.failure, complete) = (failure, end == .complete)
      for list in lists { list.endFillEnded() }
    case .older:
      (olderRunning, olderUntil) = (false, nil)
      (self.failure, complete) = (failure, end == .complete)
    case .gap(let id):
      for list in lists { list.gapLoadEnded(id, failure: failure, gaps: gaps) }
    }
    for list in lists { list.showGaps(gaps) }
    updateEnd()
  }

  /// The end row: loading while an older query runs, or the newest while nothing is covered or the list fills.
  func updateEnd() {
    let fills = lists.contains { $0.profile?.endFill != nil }
    let loading = olderRunning || (newestRunning && (coverage.floor == nil || fills))
    let end = coverage.end(loading: loading, failure: failure, complete: complete)
    for list in lists { list.setEnd(end) }
  }

  /// The newest posts and the lists again when the newest ended without an answer and discovery then finished (no
  /// relay to ask before) or the network path came back. Changes only: the state the stream starts with may be older
  /// than the first query.
  func retryNewest(after sync: any AccountSync) async {
    var before: (finished: Bool, online: Bool)?
    for await state in await sync.states() {
      let now = (finished: state.discovery.phase == .finished, online: state.paused != .networkPathDown)
      defer { before = now }
      guard let before, (now.finished && !before.finished) || (now.online && !before.online), !newestAnswered,
        !newestRunning
      else { continue }
      Task { await self.runLists() }
      await runNewest()
    }
  }

  /// The oldest post the lists hold ("With replies" holds every post "Posts" does).
  var oldestShown: Int64? { replies?.materializer.order.last?.createdAt }
}
