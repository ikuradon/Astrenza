/// The workload log of a probe report (F12): what a seed's script asked for and every batch it applied.

/// A mutation the scenario asked for (seeded script), with the row it resolved to at run time.
struct SpikeRequestedMutation: Codable, Sendable {
  let step: Int
  /// Seconds after the phase start (drag and fling: touch-down; others: first sample).
  let offset: Double
  let kind: String
  let rowID: String?
  let points: Double?
  /// Id of the tagged request (`TimelineApplyBatch.requestIDs`); `nil` for Dynamic Type.
  var request: Int?
  /// Late changes: the phase's sample count when the change was queued, the index of the first sample that can
  /// present it (the strict checker bounds "applied at once" by it).
  var sample: Int?
}

/// One applied batch that changed layout or scrolled (the workload actually run).
struct SpikeAppliedMutation: Codable, Sendable {
  /// Batch sequence number in the seed.
  let batch: Int
  /// UI update the batch was applied in (probe update index) and the step and sample it landed on.
  let frame: Int
  let step: Int?
  let sample: Int?
  let inserted: [String]
  let removed: [String]
  /// Row id to points (`nil` = expand, amount not known up front).
  let heightChanges: [String: Double?]
  let scroll: Double
  /// Ids of the tagged mutation requests this batch applied.
  var requests: [Int] = []
  /// The gap row whose load this batch applied (home replay, `TimelineApplyBatch.filledGap`), and the end it loaded
  /// (`newer` or `older`, `TimelineApplyBatch.end(of:)`).
  var filledGap: String?
  var filledEnd: String?
  /// Home replay: the tap token the batch carries (`TimelineApplyBatch.tapToken`: the fill of an upper-half tap that
  /// applies alone); `nil` when none.
  var tapToken: Int?
  /// The list coasted when the batch applied (the growth hold's scroll state, `TimelineGrowthHold.isDecelerating`):
  /// the strict checker fails a height change applied then that no release applies.
  var decelerating = false
  /// Home replay: the rows of `heightChanges` whose media box changed its layout (a single picture that learned its
  /// size), with the media frame's height in a column 100 pt wide before and after; `nil` when none.
  var mediaFrames: [String: [Double]]?
  /// Those of `mediaFrames` whose frame changed its height: the media boxes that grew their rows, the others having
  /// changed only a box's width; `nil` when none.
  var mediaGrown: [String]?
  /// Home replay: the rows of `heightChanges` whose repost drew something else below its strip (its target arrived in
  /// place of the placeholder, went back to it, or changed its own layout); `nil` when none.
  var repostGrown: [String]?
  /// Home replay: the rows of `heightChanges` whose link card changed its layout (its page's preview, its picture's
  /// aspect); `nil` when none.
  var linkGrown: [String]?
  /// Home replay: the rows of `heightChanges` whose own quote card drew something else (its note arrived in place of
  /// the small card, went back to it, or changed its media's layout), a tap's reveal apart; `nil` when none.
  var quoteGrown: [String]?
  /// Home replay: the rows of `heightChanges` whose quote card a tap revealed (it covered its note, and draws it now);
  /// `nil` when none.
  var quoteRevealed: [String]?
}
