import RelayWorld
import SyncCore

// Debug builds only, like the world loop.
#if DEBUG
  /// The automatic backfill of the world's home sync (decision 0002, "Backfill after an absence"), as the app's sync
  /// runs it: the app leaves and comes back on a free path, and tells the sync which gap rows are on screen.
  extension HomeWorld {
    /// The app goes to the background.
    public mutating func leave() {
      world.syncInput(.background)
      world.broadcast(.background)
    }

    /// The app comes back to the foreground on a path that is not metered: a return, whose backfill loads the gap rows
    /// not on screen once the resume ended.
    public mutating func returnOnFreePath() {
      world.syncInput(.meteredPath(false))
      world.broadcast(.foreground)
      world.syncInput(.foreground)
    }

    /// The list's gap rows on screen (`HomeTimelineSource.gapsOnScreenChanged`, as `Sync.setGapsOnScreen`).
    public mutating func gapsOnScreen(_ ranges: [ClosedRange<Int64>]) {
      world.syncInput(.gapsOnScreen(ranges))
    }

    /// The backfill of the last return, until it ended.
    public var backfill: Backfill? { world.sync?.backfill }

    /// The backfill pages now.
    public var isBackfilling: Bool { world.sync?.isBackfilling ?? false }

    /// The ranges the backfill pages now.
    public var backfillRanges: [ClosedRange<Int64>] {
      guard let sync = world.sync, let fill = sync.backfill?.fill else { return [] }
      return sync.ranges.values.filter { $0.fills.contains(fill) }.map { $0.since...$0.until }.sorted {
        $0.lowerBound < $1.lowerBound
      }
    }
  }
#endif
