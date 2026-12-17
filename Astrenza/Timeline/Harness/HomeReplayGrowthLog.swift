import TimelineSources

// Debug builds on the simulator only (decision 0002, "Content-sized rows"): the real-data mode of the local gate.
#if DEBUG
  import CoreGraphics
  import HomeTimeline
  import TimelineSpikeKit

  /// What the home replay knows of each kind of growth: the layout each row showed after the last batch that inserted
  /// or updated it, and per logged batch (by its sequence) the rows whose layout of that kind it changed. Each kind is
  /// read from its own layout, so a declared change that changed none of them (a release that measures a row whose
  /// layout came back, a box that changed only its width) is a growth of no kind.
  struct HomeReplayGrowthLog {
    /// A media box's layout with its frame's height in a column 100 pt wide.
    var mediaLayouts: [TimelineRowID: (key: HomeMediaLayout, height: CGFloat)] = [:]
    var mediaBySequence: [Int: Set<String>] = [:]
    /// What a repost's row drew below its strip.
    var repostLayouts: [TimelineRowID: HomeRepostLayout] = [:]
    var repostBySequence: [Int: Set<String>] = [:]
    /// A post's link card.
    var linkLayouts: [TimelineRowID: HomeLinkCardLayout] = [:]
    var linkBySequence: [Int: Set<String>] = [:]
    /// What a row's own quote card drew.
    var quoteLayouts: [TimelineRowID: HomeQuoteLayout] = [:]
    var quoteBySequence: [Int: Set<String>] = [:]
  }
#endif
