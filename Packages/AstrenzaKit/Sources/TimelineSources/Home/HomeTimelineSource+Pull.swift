import HomeTimeline
import SyncCore
import TimelineRows

/// A pull until the list said what it came to.
struct HomePull {
  /// The posts shown when it began, by row.
  let before: [TimelineRowID: HomePost]
  /// Set when what the relays sent has reached the source.
  var answer: PullRule.Answer?
}

// A pull to refresh, and the late changes that wait for one (rule R11).
extension HomeTimelineSource {
  public var waitingLateCount: Int { changes.waitingLateCount }
  public func showWaitingChanges() {
    changes.showWaitingChanges()
    rest.wake()
  }
  /// Nobody pulled: the rows that wait go in, and those on the screen keep their form (`HomeLateChange.reshape`).
  public func showWaitingRows() {
    changes.showWaitingChanges(all: false)
    rest.wake()
  }
  public var showsWaitingRequested: Bool { changes.showsWaitingRequested }
  public var hasUnappliedChanges: Bool { !pending.isEmpty || changes.holdsStructure }

  /// Pull-to-refresh: shows what waits and runs the fetch; `isRefreshing` stays true until the fetch returns. What it
  /// brought is what the user pulled for, so its late posts, between two shown ones, go in with it too. So do the mutes
  /// (`pullMutes()`).
  public func refresh() {
    showWaitingChanges()
    askForRoom()
    guard let refreshAction, !isRefreshing, let pulls else { return settleMutes() }
    isRefreshing = true
    let round = pulls.begin()
    pull = HomePull(before: rows.reduce(into: [:]) { $0[$1.id] = shownPost($1) })
    refreshTask = Task { [weak self] in
      await self?.pullMutes()
      await refreshAction(round)
      round.hear(.ended)
      round.hear(.seen)
      guard let self else { return }
      showWaitingChanges()
      askForRoom()
      isRefreshing = false
      pull?.answer = round.answer
    }
  }

  /// Once all that a pull brought shows, in the tick whose poll ends the refresh, the list says what came of it.
  func sayWhatThePullBrought() {
    guard let ended = pull, let answer = ended.answer, !hasUnappliedChanges else { return }
    guard !showsWaitingRequested || waitingLateCount == 0 else { return }
    pull = nil
    pulls?.end(answer, hasNew: hasNewPost(since: ended.before))
  }

  /// The relays asked for the newest posts have answered so far as `answers` says: under a list without a post the planet
  /// shows it. Until `pulls.first.end()`.
  public func hearFirst(_ answers: RelayAnswers) {
    if !rows.contains(where: \.content.isPost) { pulls?.first.hear(answers) }
  }

  /// The reader left the list: what a pull came to is not said to who comes back, who no longer waits for it.
  public func forgetPull() { pull = nil }

  /// A post shows that did not before, or somebody joined a row. Not below all those, nor in the last of them unless it
  /// is somebody newer: older ones the end of the list loaded meanwhile.
  private func hasNewPost(since before: [TimelineRowID: HomePost]) -> Bool {
    let old = rows.lastIndex { before[$0.id] != nil } ?? rows.endIndex
    if old < rows.endIndex, let post = shownPost(rows[old]), let shown = before[rows[old].id], post.order < shown.order
    {
      return true
    }
    return rows[..<old].contains { row in
      guard let post = shownPost(row) else { return false }
      return before[row.id].map { $0.crowd?.arrived ?? 0 < post.crowd?.arrived ?? 0 } ?? true
    }
  }

  private func shownPost(_ row: TimelineRowModel) -> HomePost? {
    if case .post(let post) = row.content { post } else { nil }
  }
}
