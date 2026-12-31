import TimelineRows

/// The source's frames (decision 0018): one tick per display frame while something moves or arrives, some ten a second
/// while the list stands still and the ticks find nothing. A tick polls the hold and applies in one go, at any rate, so
/// what a momentum holds does not depend on how often it runs.
extension HomeTimelineSource {
  public func start() {
    host.frames.start { [weak self] now in self?.tick(now: now) }
    rest.wake()
  }

  public func stop() {
    host.frames.stop()
    refreshTask?.cancel()
    forgetPull()
    // A list whose frames stopped shows no row: the backfill may load what it showed.
    if !toldGapsOnScreen.isEmpty {
      toldGapsOnScreen = []
      gapsOnScreenChanged?([])
    }
  }

  public func wakeFrames() { rest.wake() }

  /// Nothing moves the list, and nothing it held or was asked for is still to apply.
  var isAtRest: Bool { changes.held.isEmpty && !isRefreshing && growthHold?.isAtRest != false }

  /// After the batch and the resolvers, whatever the tick applied. `isIdle`: nothing.
  func endTick(isIdle: Bool) {
    sayWhatThePullBrought()
    tellGapsOnScreen()
    requestSpanCounts()
    requestRangeCount()
    loadNearby()
    rest.ticked(isIdle: isIdle && isAtRest)
    #if DEBUG
      tickEnded?()
    #endif
  }

  /// The posts, the reader's place among them or the span changed: the unread posts are counted again in the next tick.
  func countChanged() {
    countIsStale = true
    rest.wake()
  }
}
