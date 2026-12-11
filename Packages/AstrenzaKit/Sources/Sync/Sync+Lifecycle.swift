import RelayPool
import SyncCore

// The app's lifecycle and network path: the order in which the sync machine and the pool hear of them.
extension Sync {
  /// The app entered the foreground (true) or the background (false). Going to the background, the sync machine
  /// pauses before the pool closes the sessions (see `setNetworkPath`).
  public func setForeground(_ value: Bool) async {
    if value {
      await pool.setForeground(true)
      await enqueue(.sync(.foreground))
    } else {
      await enqueue(.sync(.background))
      if let beforePoolPause { await beforePoolPause() }
      await pool.setForeground(false)
    }
  }

  /// A path that goes away reaches the sync machine before the pool. The pool then closes the sessions, and its
  /// reports of them come through its output at any time after; in the other order they could reach the machine
  /// first, and a range that was paging would end as stalled on an unreachable relay instead of paused (decision
  /// 0002: a range reports the path down). This way they find every range paused, and the stall of an ended range is
  /// ignored. A path that comes back reaches the pool first, so the paging the machine resumes finds sessions that
  /// may connect.
  public func setNetworkPath(_ status: NetworkPathStatus) async {
    if status.available {
      await pool.setNetworkPath(status)
      await enqueue(.sync(.networkPath(available: true)))
    } else {
      await enqueue(.sync(.networkPath(available: false)))
      if let beforePoolPause { await beforePoolPause() }
      await pool.setNetworkPath(status)
    }
  }

  /// Follows the app's lifecycle until the returned task is cancelled. It subscribes first, then reads the snapshot and
  /// applies it, then applies only the changes numbered after the snapshot (decision 0002, M2b-5 shell line: the
  /// production caller subscribes before reading the snapshot).
  public func follow(lifecycle source: some ApplicationLifecycleSource) async -> Task<Void, Never> {
    let subscription = source.subscribe()
    let snapshot = await subscription.snapshot()
    await setForeground(snapshot.isForeground)
    return Task { [weak self] in
      for await change in subscription.changes where change.number > snapshot.after {
        await self?.setForeground(change.isForeground)
      }
    }
  }

  /// Follows a network path source until the returned task is cancelled.
  public func follow(paths source: some NetworkPathSource) -> Task<Void, Never> {
    let statuses = source.statuses()
    return Task { [weak self] in
      for await status in statuses { await self?.setNetworkPath(status) }
    }
  }

  func holdPoolPauses(with hook: @escaping @Sendable () async -> Void) {
    beforePoolPause = hook
  }
}
