import HomeTimeline
import TimelineSources

// MARK: - The timeline in the Home tab

/// Home and the user's own timelines share the Home tab: one has a model at a time, the others are places in the store.
extension AccountTabsModel {
  /// Runs the timeline shown, and the next one when another is chosen, until the task is cancelled.
  func runShownTimeline() async {
    var shown: HomeTimelineModel?
    while !Task.isCancelled, shown !== home {
      // The place left last may be the one this timeline opens at.
      await placeSaved?.value
      let model = home
      shown = model
      let run = Task { await model.run() }
      homeRun = run
      await withTaskCancellationHandler {
        await run.value
      } onCancel: {
        run.cancel()
      }
    }
  }

  /// Another timeline was chosen, or the one shown was deleted or has other conditions, which its list takes over as a
  /// new one, at the place it was left at. What the sync stored for the list that goes is in the
  /// store, where the next one reads it. Returns the save of the place it was left at.
  func showChosenTimeline() -> Task<Void, Never>? {
    let shown = timelines.shown
    guard home.timeline?.id != shown?.id || home.timeline?.contents != shown?.contents else { return placeSaved }
    // Of a timeline that is not shown any more there is nothing to narrow.
    if let narrowed = homePath.firstIndex(where: { $0.target == .narrowed }) { homePath.removeSubrange(narrowed...) }
    let left = home
    let next = HomeTimelineModel(session: session, timeline: shown)
    let (earlier, save) = (placeSaved, left.leave())
    placeSaved = Task {
      await earlier?.value
      await save?.value
    }
    left.isReplaced(by: next)
    home = next
    homeRun?.cancel()
    return placeSaved
  }

  /// Shows only these posts of the timeline in the Home tab, over it, or all of them again, which is that timeline as it
  /// was left.
  func narrowHome(to sort: HomeCondition.Sort) {
    guard case .narrowed(let narrowed)? = homePath.last.flatMap(screen(for:)) else {
      if home.source != nil, home.narrowings.contains(sort) {
        push(.narrowed, .narrowed(NarrowedTimeline(home, to: sort)), on: .home)
      }
      return
    }
    if sort == .everything { homePath.removeLast() } else { narrowed.narrow(to: sort) }
  }

  /// The Home tab comes to the front with this timeline.
  func showHome(_ timeline: UserTimeline) {
    homePath = []
    timelines.show(timeline.id)
    selection = .home
  }
}
