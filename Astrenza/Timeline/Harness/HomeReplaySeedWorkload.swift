// Debug builds on the simulator only (decision 0002, M2b-6b part 2): the real-data mode of the local gate.
#if DEBUG
  /// What one seed's trace brought on screen in the home replay, and the requirements on it.
  struct HomeReplaySeedWorkload: Codable, Sendable {
    /// Batches in the trace, and those replayed.
    var traceBatches = 0
    var replayedBatches = 0
    /// Virtual milliseconds the trace covers, and those replayed.
    var duration: Int64 = 0
    var virtualMilliseconds: Int64 = 0
    /// Rows of the first page (shown before the trace replays), then rows the trace's batches applied, by kind.
    var firstPage = 0
    var topInserted = 0
    var lateInserted = 0
    var appended = 0
    var removed = 0
    var resolved = 0
    /// Gap loads of the trace delivered on a tap, and the posts they applied (UX-3).
    var gapLoads = 0
    var filled = 0
    /// Rows of the relaunch's first page (UX-2), counted apart like the first page, and whether it showed the scan row.
    var restoredPage = 0
    var relaunchScanRow = false
    /// Posts the scan row's reads applied.
    var scanned = 0
    /// Late changes that waited on screen (R11) until they were shown between phases.
    var waitedOnScreen = 0
    /// Top inserts held during a fling's deceleration and released at its end.
    var heldReleased = 0
    /// Link pages, picture sizes and looked-up notes answered (`HomeReplayPreviews`), rows whose height change a batch
    /// declared (a growth, a quote card a tap revealed, or a measurement whose layout came back, such as a held repost's
    /// target deleted before the release), and layout items a fling held until its end (the parked answers, received in
    /// the coast); then the growths by kind, each from its own evidence in the batch: a media box's
    /// (`SpikeAppliedMutation.mediaGrown`), a repost's (`SpikeAppliedMutation.repostGrown`), a link card's
    /// (`SpikeAppliedMutation.linkGrown`) and a quote card's (`SpikeAppliedMutation.quoteGrown`), each also held, and the
    /// reveals (`SpikeAppliedMutation.quoteRevealed`).
    var previewsAnswered = 0
    var growths = 0
    var growthsHeld = 0
    var mediaGrowths = 0
    var mediaGrowthsHeld = 0
    var repostGrowths = 0
    var repostGrowthsHeld = 0
    var linkGrowths = 0
    var linkGrowthsHeld = 0
    var quoteGrowths = 0
    var quoteGrowthsHeld = 0
    var quoteReveals = 0
    var problems: [String] = []
    var requirements: [SpikeRequirement] = []

    /// The seed's requirements: its trace brought every kind of change on screen. `gapLoadsOfTrace`: the trace's gap
    /// loads.
    mutating func judge(gapLoadsOfTrace: Int?) {
      requirements = [
        SpikeRequirement(
          name: "the whole trace replayed",
          met: traceBatches > 0 && replayedBatches == traceBatches && virtualMilliseconds >= duration
            && problems.isEmpty),
        SpikeRequirement(name: "top inserts applied", met: topInserted > 0),
        SpikeRequirement(name: "late inserts applied", met: lateInserted > 0),
        SpikeRequirement(name: "removals applied", met: removed > 0),
        SpikeRequirement(name: "resolves applied", met: resolved > 0),
        SpikeRequirement(
          name: "link cards grew their rows, declared",
          met: linkGrowths > 0),
        SpikeRequirement(name: "media boxes grew their rows, declared", met: mediaGrowths > 0),
        SpikeRequirement(name: "repost targets grew their rows, declared", met: repostGrowths > 0),
        SpikeRequirement(
          name: "a growth (link, media, repost or quote) held during a fling and released at its end",
          met: growthsHeld > 0),
        SpikeRequirement(name: "top inserts held during a fling and released at its end", met: heldReleased > 0),
        SpikeRequirement(
          name: "every gap load of the trace delivered on a tap", met: gapLoads > 0 && gapLoads == gapLoadsOfTrace),
        SpikeRequirement(name: "posts of a gap load applied", met: filled > 0),
        SpikeRequirement(name: "the relaunch showed its first page", met: restoredPage > 0),
        SpikeRequirement(name: "the relaunch showed the scan row", met: relaunchScanRow),
      ]
    }
  }
#endif
