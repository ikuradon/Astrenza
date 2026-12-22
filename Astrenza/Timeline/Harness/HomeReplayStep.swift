import TimelineSources

// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  import HomeTimeline
  import TimelineSpikeKit

  /// One step of a seed's home replay.
  struct HomeReplayStep: Sendable {
    enum Action: Sendable {
      /// The reader rests while the trace replays up to `through` virtual milliseconds (the trace's end when `nil`).
      case read(through: Int64?)
      /// A real drag down the list.
      case drag(distance: Double, duration: Double)
      /// A real fling down the list.
      case fling(distance: Double)
      /// The reader taps the gap row of the trace's gap load `load` (UX-3), resting; the load ends as `outcome` says.
      case loadGap(load: Int, outcome: HomeReplayGapOutcome)
      /// The in-process relaunch restores the saved reading position (UX-2).
      case relaunch
      /// The reader taps the relaunched list's scan row where its place names `end`, resting; `tap` says what happens
      /// before an older end's read answers.
      case scan(end: HomeLoadEnd, tap: HomeReplayScanTap)
    }

    let index: Int
    let kind: ProbePhaseKind
    let action: Action
    /// Seconds an interaction lasts at least, from the touch-down.
    var duration = 1.0

    /// The steps of every seed. The first phase covers the sync's first pages, relay C's history arriving as late
    /// inserts, and the first profiles; the drag and the fling come while the live posts arrive; the fifth phase
    /// replays the rest of the trace. Then the trace's gap loads, each on a tap of its row: relay B's gap in the middle
    /// (posts apply above the row), the gap at the bottom while relay A drops (the load stalls), the same gap once
    /// relay A is back (it closes); the relaunch, with more posts above the saved one than its window reads; and taps
    /// on its scan row from each half of the list: the lower half loads the newer end, the upper half the older end,
    /// once with an inset change between the tap and its read (the fill keeps the post at the top) and once with
    /// nothing between them (the upper-half exception keeps the row right below the scan row). Before that last step the
    /// reader taps the unread badge, so it starts with every post read.
    static let all = [
      HomeReplayStep(index: 0, kind: .topInserts, action: .read(through: 12_000)),
      HomeReplayStep(index: 1, kind: .drag, action: .drag(distance: -260, duration: 1.0)),
      HomeReplayStep(index: 2, kind: .resolves, action: .read(through: 30_000)),
      HomeReplayStep(index: 3, kind: .fling, action: .fling(distance: -420), duration: 1.5),
      HomeReplayStep(index: 4, kind: .resolves, action: .read(through: nil)),
      HomeReplayStep(index: 5, kind: .gapLoad, action: .loadGap(load: 0, outcome: .loaded)),
      HomeReplayStep(index: 6, kind: .gapLoad, action: .loadGap(load: 1, outcome: .failed)),
      HomeReplayStep(index: 7, kind: .gapLoad, action: .loadGap(load: 2, outcome: .closed)),
      HomeReplayStep(index: 8, kind: .relaunchRestore, action: .relaunch, duration: 2),
      HomeReplayStep(index: 9, kind: .gapLoad, action: .scan(end: .newer, tap: .plain)),
      HomeReplayStep(index: 10, kind: .gapLoad, action: .scan(end: .older, tap: .tokenEnded)),
      HomeReplayStep(index: 11, kind: .gapLoad, action: .scan(end: .older, tap: .exception)),
    ]
  }
#endif
