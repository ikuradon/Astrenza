import RelayPool
import SyncCore

// The app's lifecycle and network path: the order in which the sync machine and the pool hear of them.
extension Sync {
  /// The app entered the foreground (true) or the background (false). Going to the background, the sync machine
  /// pauses before the pool closes the sessions (see `setNetworkPath`).
  public func setForeground(_ value: Bool) async { await setPlace(AppPlace(isForeground: value)) }

  /// `leaving`: the sync machine pauses as in the background, so nothing new is asked, but the pool keeps its sessions
  /// and the outbox sends on.
  public func setPlace(_ place: AppPlace) async {
    await inTurn {
      if place != .front { $0.isLeaving = place == .leaving }
      if place == .front {
        await $0.powerModeChanged()
        await $0.settleBudget()
        await $0.pool.setForeground(true)
        await $0.betweenLifecycleSteps?()
        await $0.enqueue(.sync(.foreground))
      } else {
        await $0.enqueue(.sync(.background))
        await $0.betweenLifecycleSteps?()
        await $0.pool.setForeground(place.keepsConnections)
      }
    }
  }

  /// An available path also tells the machine whether it is metered (expensive or constrained): the automatic backfill
  /// runs only on one that is not. A path that goes away says nothing about the link, so the last answer stays.
  ///
  /// A path that goes away reaches the sync machine before the pool. The pool then closes the sessions, and its
  /// reports of them come through its output at any time after; in the other order they could reach the machine
  /// first, and a range that was paging would end as stalled on an unreachable relay instead of paused (decision
  /// 0002: a range reports the path down). This way they find every range paused, and the stall of an ended range is
  /// ignored. A path that comes back reaches the pool first, so the paging the machine resumes finds sessions that
  /// may connect.
  public func setNetworkPath(_ status: NetworkPathStatus) async {
    await inTurn {
      if status.available {
        await $0.noteLowData(status.isConstrained)
        await $0.pool.setNetworkPath(status)
        await $0.betweenLifecycleSteps?()
        await $0.enqueue(.sync(.meteredPath(status.isExpensive || status.isConstrained)))
        await $0.enqueue(.sync(.networkPath(available: true)))
      } else {
        await $0.enqueue(.sync(.networkPath(available: false)))
        await $0.betweenLifecycleSteps?()
        await $0.pool.setNetworkPath(status)
      }
    }
  }

  /// The ranges of the gap rows the home timeline shows on screen now: the automatic backfill leaves them to the user
  /// (decision 0002, "Backfill after an absence"). The list reports a change; a row that comes on screen while it loads
  /// shows what the load brings like a late insert. Not compared with the last value handled: a report queued behind a
  /// busy input would make an equal later one look unchanged, and the last report would be lost.
  public func setGapsOnScreen(_ ranges: [ClosedRange<Int64>]) async {
    guard !stopped else { return }
    await enqueue(.sync(.gapsOnScreen(ranges)))
  }

  /// Runs a path or lifecycle change once the one asked for before it has ended, so the pool and the machine both end
  /// at the last change. The two directions take their steps in opposite orders across an await: a change that came
  /// while an older one was between its steps would otherwise finish first, and the older one's last step would leave
  /// the pool offline or in the background while the machine follows the newer one, with no pause shown. Skipping the
  /// older change's last step instead would still rely on the pool running the two changes' calls in the order they
  /// were made, which actor scheduling does not promise across tasks.
  private func inTurn(_ change: @escaping @Sendable (isolated Sync) async -> Void) async {
    lifecycleChangesAsked += 1
    let previous = lastLifecycleChange
    let current = Task {
      await previous?.value
      await change(self)
    }
    lastLifecycleChange = current
    await current.value
  }

  /// Follows the app's lifecycle until the returned task is cancelled. It subscribes first, then reads the snapshot and
  /// applies it, then applies only the changes numbered after the snapshot (decision 0002, M2b-5 shell line: the
  /// production caller subscribes before reading the snapshot).
  public func follow(lifecycle source: some ApplicationLifecycleSource) async -> Task<Void, Never> {
    let subscription = source.subscribe()
    let snapshot = await subscription.snapshot()
    await setPlace(snapshot.place)
    return Task { [weak self] in
      for await change in subscription.changes where change.number > snapshot.after {
        await self?.setPlace(change.place)
      }
    }
  }

  func holdLifecycleSteps(with hook: @escaping @Sendable () async -> Void) {
    betweenLifecycleSteps = hook
  }
}
