import HomeTimeline
import TimelineRows

/// A pull until the list said what it came to.
struct HomePull {
  /// The rows shown when it began.
  let before: Set<TimelineRowID>
  /// Set when what the relays sent has reached the source.
  var answer: PullRule.Answer?
}

// A pull to refresh, and the late changes that wait for one (rule R11).
extension HomeTimelineSource {
  public var waitingLateCount: Int { changes.waitingLateCount }
  public func showWaitingChanges() { changes.showWaitingChanges() }
  public var showsWaitingRequested: Bool { changes.showsWaitingRequested }
  public var hasUnappliedChanges: Bool { !pending.isEmpty || changes.holdsStructure }

  /// Pull-to-refresh: shows what waits and runs the fetch; `isRefreshing` stays true until the fetch returns. What it
  /// brought is what the user pulled for, so its late posts, between two shown ones, go in with it too. So do the mutes
  /// (`pullMutes()`).
  public func refresh() {
    showWaitingChanges()
    guard let refreshAction, !isRefreshing, let pulls else { return settleMutes() }
    isRefreshing = true
    let round = pulls.begin()
    pull = HomePull(before: Set(rowIDs))
    refreshTask = Task { [weak self] in
      await self?.pullMutes()
      await refreshAction(round)
      round.hear(.ended)
      guard let self else { return }
      showWaitingChanges()
      isRefreshing = false
      pull?.answer = round.answer
    }
  }

  /// Once all that a pull brought shows, in the tick whose poll ends the refresh control, the list says what came of it.
  func sayWhatThePullBrought() {
    guard let ended = pull, let answer = ended.answer, !hasUnappliedChanges else { return }
    guard !showsWaitingRequested || waitingLateCount == 0 else { return }
    pull = nil
    pulls?.end(answer, hasNew: hasNewPost(since: ended.before))
  }

  /// The reader left the list: what a pull came to is not said to who comes back, who no longer waits for it.
  public func forgetPull() { pull = nil }

  /// A post shows that did not before; not one below all those, which the end of the list loaded meanwhile.
  private func hasNewPost(since before: Set<TimelineRowID>) -> Bool {
    let old = rows.lastIndex { $0.content.isPost && before.contains($0.id) } ?? rows.endIndex
    return rows[..<old].contains { $0.content.isPost && !before.contains($0.id) }
  }
}
