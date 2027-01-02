import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import SyncCore
import TimelineSources
import TimelineSpikeKit

// MARK: Queries
extension ProfileTimelineModel {
  /// What a query runs for: the end row stands for the newest and the older ones, no row for a hole's.
  enum Load: Hashable {
    case newest
    case older
    case hole
  }

  /// Runs `spec` and returns how it ended once it did; `nil` when the task was cancelled or the stream ended first.
  /// What it brings reaches the lists as the store's batches (`show`): the stream's own batches are not read.
  /// `answered` is called for each relay's answer, with those before it.
  func ended(
    _ spec: QuerySpec, on sync: any AccountSync, answered: @MainActor (RelayAnswers) -> Void = { _ in }
  ) async -> QueryEnd? {
    for await update in await sync.query(spec, readsLocal: false) {
      switch update {
      case .answered(let answers): answered(answers)
      case .ended(let end): return end
      case .local, .stored, .found: break
      }
    }
    return nil
  }

  /// The author's newest posts, for `pull` when they are asked by one. A list that shows no post takes what it brings
  /// as the end row's fill.
  func runNewest(for pull: PullRound? = nil) async {
    guard beginNewest(for: pull) else { return }
    await finishNewest()
  }

  /// Marks the newest query running; `false` when one runs already.
  func beginNewest(for pull: PullRound? = nil) -> Bool {
    guard sync != nil, !newestRunning else { return false }
    (newestRunning, newestPull) = (true, pull)
    for list in lists { list.beginEndFill() }
    updateEnd()
    return true
  }

  /// Runs the newest query begun and handles its end; one asked again meanwhile runs after it.
  func finishNewest() async {
    defer {
      let waiters = newestWaiters
      newestWaiters = []
      for waiter in waiters { waiter.resume() }
    }
    guard let sync else {
      newestRunning = false
      return
    }
    let end = await askNewest(on: sync)
    guard self.sync === sync else { return }
    newestRunning = false
    for list in lists { list.pulls?.first.end() }
    guard let end else { return }
    await handle(end, of: .newest)
    if newestAgain {
      newestAgain = false
      await runNewest(for: newestPull)
    }
  }

  /// Asks for the newest posts, and once more when a pull came meanwhile: the relays that had answered before it would
  /// not answer it, and it may be that only a silent one is left.
  private func askNewest(on sync: any AccountSync) async -> QueryEnd? {
    while true {
      newestAnew = false
      let query = Task.immediate {
        await ended(subject.spec(), on: sync) { answers in
          // A person's lists are asked for too, and may name other relays for the posts.
          let answers = author == nil ? answers : answers.goingOn
          newestPull?.hear(answers)
          for list in lists { list.hearFirst(answers) }
        }
      }
      newestQuery = query
      let end = await withTaskCancellationHandler {
        await query.value
      } onCancel: {
        query.cancel()
      }
      if end == .complete { newestPull?.hear(.answered) }
      guard end == nil, newestAnew, !Task.isCancelled, self.sync === sync else { return end }
    }
  }

  /// A pull: the newest posts and the author's lists again; every stretch that may miss posts is asked for again as the
  /// reader comes near it. When the pull is over, the newest posts stored by then and what the person pinned show with
  /// it; what comes later goes in as it does without a pull. The mutes reach every list, the one pulled by itself.
  func pulled(until pull: PullRound) async {
    for list in lists where list !== shown { await list.pullMutes() }
    for list in lists { list.setHoles(holes, again: true) }
    // A mute that ended, or began, may have changed which one shows.
    await readPins()
    posts?.showWaitingPins()
    if pull.answer == nil {
      Task {
        await askAnew(for: pull)
        pull.hear(.ended)
      }
    }
    await pull.over()
    if let feed, let newestShown { await receiveNewest(since: newestShown, from: feed) }
    posts?.showWaitingPins()
  }

  /// Only the answers about posts count for the pull; it still waits for the lists while it may.
  private func askAnew(for pull: PullRound) async {
    let relaysChanged = Task { await queryLists() }
    Task { if await relaysChanged.value { await askNewestAgain() } }
    if newestRunning {
      (newestPull, newestAnew) = (pull, true)
      newestQuery?.cancel()
      await withCheckedContinuation { newestWaiters.append($0) }
    } else {
      await runNewest(for: pull)
    }
    _ = await relaysChanged.value
  }

  /// The author's lists, as `question` asked for them already when there is one. When the relay list they store names
  /// other write relays than before, the newest posts are asked again: the relays covered already page only their newest
  /// page.
  func runLists(_ question: Task<QueryEnd?, Never>? = nil) async {
    if await queryLists(question) { await askNewestAgain() }
  }

  /// Asks for the author's lists and takes what the store then holds of them, what they pinned too; whether they write to
  /// other relays than before.
  private func queryLists(_ question: Task<QueryEnd?, Never>? = nil) async -> Bool {
    guard let sync, let feed, let author else { return false }
    let answer = if let question { await question.value } else { await ended(Self.listsSpec(author), on: sync) }
    guard let end = answer, self.feed === feed else { return false }
    let missing = await readPins()
    Task { await lookUpPins(missing) }
    let stored = (try? await feed.lists()) ?? []
    guard self.feed === feed else { return false }
    if end == .complete { session.links.profilesAnswered(of: [author]) }
    let isNamed = stored.contains { $0.kind == 0 }
    if isNamed { takeHeader(stored, of: author, isWhole: true) }
    settle()
    let isMoved = takeRelays(stored, of: author)
    if !isNamed || writeRelays.isEmpty {
      Task { await askIndexes(about: author, on: sync, feed, isWhole: end == .complete) }
    }
    return isMoved
  }

  /// The relays they are read from have no profile of them, or nobody knows where they write: the index relays are asked
  /// at once, and until then the header waits. A relay list found there has the newest posts asked for again.
  private func askIndexes(about author: PublicKey, on sync: any AccountSync, _ feed: ProfileFeed, isWhole: Bool) async {
    _ = await sync.lookUpProfiles([author], for: .opened)
    let stored = (try? await feed.lists()) ?? []
    guard self.feed === feed else { return }
    takeHeader(stored, of: author, isWhole: isWhole)
    if takeRelays(stored, of: author) { await askNewestAgain() }
  }

  /// Not only from the store's batches: one of them may still be on its way. `isWhole`: the relays that were asked first
  /// all answered, so somebody without a profile has none.
  private func takeHeader(_ stored: [Event], of author: PublicKey, isWhole: Bool) {
    for list in lists { list.headerAnswered(stored) }
    if stored.contains(where: { $0.kind == 0 }) {
      ResolverDisplay.shared.lookedUp(ProfileLookupResult(found: [author]))
    } else if isWhole {
      ResolverDisplay.shared.lookedUp(ProfileLookupResult(notFound: [author]))
    }
  }

  /// The account's own profile, written here just now, is in `batch`: whoever wrote it looks for it, so the header has its
  /// height at once. What another app wrote waits.
  func showWrittenProfile(_ batch: [Event]) {
    guard author == session.account, let profile = session.writer.writtenProfile,
      batch.contains(where: { $0.id == profile })
    else { return }
    shown?.askForRoom()
  }

  /// Whether they write to other relays than was known.
  private func takeRelays(_ stored: [Event], of author: PublicKey) -> Bool {
    let relays = QueryPlanner.writeRelays(of: author, lists: stored)
    guard relays != writeRelays else { return false }
    writeRelays = relays
    return true
  }

  private func askNewestAgain() async {
    if newestRunning {
      newestAgain = true
    } else {
      await runNewest(for: newestPull)
    }
  }

  /// The next older posts: the next stored page while the store holds more than the lists read, else the relays are
  /// asked for the posts older than the oldest one shown, or below the floor when that is newer: posts one relay alone
  /// brought may show further down, and what the others hold above them still misses. The posts a query brings
  /// show as they arrive, not only once every relay answered: those below the oldest shown post append above the end
  /// row, and one between shown posts (a later relay's) is a late insert (R11).
  func runOlder() async {
    guard let sync, let feed, !olderRunning else { return }
    olderRunning = true
    if let below = storedBelow {
      updateEnd()
      await receiveStored(since: coverage.shownFrom, below: below, from: feed)
      guard self.feed === feed else { return }
      olderRunning = false
      return updateEnd()
    }
    let until = [oldestShown, coverage.shownFrom].compactMap { $0 }.max()
    olderUntil = until
    updateEnd()
    let end = await ended(subject.spec(until: until), on: sync)
    guard let end, self.sync === sync else {
      (olderRunning, olderUntil) = (false, nil)
      return
    }
    await handle(end, of: .older)
  }

  /// The reader came near a stretch between shown posts whose posts may be missing: it is asked for, after the ones
  /// before it. What it brings lands like any late insert; when it fails, the next pull asks again. Below the floor it
  /// asks as far down as an older page: a relay's few posts there would else cut the others' into a query each.
  func loadHole(_ range: ClosedRange<Int64>) {
    holesToLoad.append(range)
    guard let sync, !holeRunning else { return }
    holeRunning = true
    Task {
      while self.sync === sync, !holesToLoad.isEmpty {
        let next = holesToLoad.removeFirst()
        let since = next.upperBound < coverage.floor ?? .min ? ProfileCoverage.queryFloor : next.lowerBound
        let spec = subject.spec(since: since, until: next.upperBound)
        if let end = await ended(spec, on: sync), self.sync === sync { await handle(end, of: .hole) }
      }
      if self.sync === sync { holeRunning = false }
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

  /// Reads the coverage again: the posts it newly proves below the floor append (with a page of the store still to
  /// read, they come with it), and the end row says how the load ended. A newest query's posts are read from the store
  /// too: they show now (`finish`), and their batch may still be on its way.
  func apply(_ end: QueryEnd, of load: Load) async {
    guard let sync, let feed else { return }
    let change = coverage.take(await covered(after: end, on: sync))
    let failure = ProfileCoverage.failure(end, grew: change.grew)
    if load == .newest, whole?.profile?.endFill != nil {
      await receiveStored(since: coverage.shownFrom, from: feed)
    } else {
      if let proven = change.proven, storedBelow == nil {
        await receiveStored(since: proven.lowerBound, until: proven.upperBound, from: feed)
      }
      if load == .newest, let newestShown { await receiveNewest(since: newestShown, from: feed) }
    }
    guard self.feed === feed else { return }
    endsHandled += 1
    finish(load, end: end, failure: failure)
  }

  /// Where the relays that answer cover the author's posts. One that stays silent would hold the floor where its own
  /// old coverage ends, so the relays that stopped are left out when nothing was gained with them.
  private func covered(after end: QueryEnd, on sync: any AccountSync) async -> [ClosedRange<Int64>] {
    let spec = subject.spec()
    let ranges = await sync.queryCoverage(spec, leavingOut: [])
    let silent = ProfileCoverage.unanswered(end)
    guard !silent.isEmpty, !coverage.grows(ranges) else { return ranges }
    return await sync.queryCoverage(spec, leavingOut: silent)
  }

  /// The next stored page of a stretch, to every list; what it leaves comes with the pages after it (`storedBelow`).
  private func receiveStored(
    since: Int64?, until: Int64? = nil, below: TimelineCursor? = nil, from feed: ProfileFeed
  ) async {
    do {
      let page = try await feed.posts(since: since, until: until, below: below)
      guard self.feed === feed else { return }
      noteRead(page)
      for list in lists { list.receive(page.events, context: page.context, muted: page.muted) }
    } catch {
      // Not read again by itself: the tap on the end row tries the next page.
      (problem, storedBelow) = (Self.readProblem, nil)
    }
  }

  /// The stored posts from the newest shown one up.
  private func receiveNewest(since: Int64, from feed: ProfileFeed) async {
    guard let page = try? await feed.posts(since: since), self.feed === feed else { return }
    for list in lists { list.receive(page.events, context: page.context, muted: page.muted) }
  }

  /// How a load ended. The newest posts show now, since the reader asked for them by opening the profile or by a pull;
  /// but not when that pull was over already.
  private func finish(_ load: Load, end: QueryEnd, failure: String?) {
    switch load {
    case .newest:
      if failure == nil { newestAnswered = true }
      (self.failure, complete) = (failure, end == .complete)
      for list in lists {
        list.endFillEnded()
        if newestPull?.answer == nil { list.showWaitingRows() }
        list.opened()
      }
    case .older:
      (olderRunning, olderUntil) = (false, nil)
      (self.failure, complete) = (failure, end == .complete)
    case .hole: break
    }
    for list in lists { list.setHoles(holes) }
    updateEnd()
  }

  /// The stretches between the lists' posts whose posts may be missing. While an older query runs, none at or below the
  /// second it asks from: the posts it brought show before it claims their stretch, and that stretch is still loading.
  private var holes: [ClosedRange<Int64>] {
    coverage.holes(shown: whole?.materializer.order.map(\.createdAt) ?? []).filter { hole in
      olderUntil.map { hole.lowerBound > $0 } ?? true
    }
  }

  /// Each list's end row: loading while older posts load, or the newest while nothing is covered or that list fills. While the
  /// store holds more, nothing else that went wrong stands in the way of the next page.
  func updateEnd() {
    for list in lists {
      let fills = list.profile?.endFill != nil
      let loading = olderRunning || (newestRunning && (coverage.floor == nil || fills))
      list.setEnd(
        storedBelow != nil && !loading ? .more : coverage.end(loading: loading, failure: failure, complete: complete))
    }
  }

  /// The newest posts and the lists again when the newest ended without an answer and discovery then finished (no
  /// relay to ask before) or the network path came back; the path back also lets the end go on after a failure. Changes
  /// only: the state the stream starts with may be older than the first query.
  func retryNewest(after sync: any AccountSync) async {
    var before: (finished: Bool, online: Bool)?
    for await state in await sync.states() {
      let now = (finished: state.discovery.phase == .finished, online: state.paused != .networkPathDown)
      defer { before = now }
      guard let before, (now.finished && !before.finished) || (now.online && !before.online) else { continue }
      if newestAnswered, now.online, failure != nil {
        failure = nil
        updateEnd()
      }
      guard !newestAnswered, !newestRunning else { continue }
      Task { await self.runLists() }
      await runNewest()
    }
  }

  /// The list that holds every post: "With replies" those of the other tabs too, or a hashtag's one.
  private var whole: HomeTimelineSource? { replies ?? posts }

  /// The oldest post the lists hold, or left out for a mute: a stretch of muted posts is not asked for again.
  var oldestShown: Int64? { whole?.materializer.oldestRead?.createdAt }
  private var newestShown: Int64? { whole?.materializer.newestRead?.createdAt }
}
