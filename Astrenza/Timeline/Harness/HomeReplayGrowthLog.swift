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

  /// The growths one applied batch names, by kind, as the workload log gives them: none for a first page's batch, and
  /// none of any kind for a row a tap revealed, even when a link page, a picture's size or a note resolved for it on
  /// the reveal's tick. A reveal is a declared change of no growth class, so it never stands in for a class's evidence.
  struct HomeReplayBatchGrowths: Equatable {
    var media: [String] = []
    /// The media frames' heights before and after of the rows whose media layout changed, `media`'s included.
    var mediaFrames: [String: [Double]] = [:]
    var reposts: [String] = []
    var links: [String] = []
    var quotes: [String] = []
    var revealed: [String] = []

    /// Each kind's rows as its own layout read them (`grown`, `grown.mediaFrames` included), classified for a batch
    /// of the first page (`firstPage`) or of the trace that revealed `revealed`.
    init(classifying grown: Self, revealed: [String], firstPage: Bool) {
      let classified = { (row: String) in !firstPage && !revealed.contains(row) }
      media = grown.media.filter(classified)
      mediaFrames = grown.mediaFrames.filter { classified($0.key) }
      reposts = grown.reposts.filter(classified)
      links = grown.links.filter(classified)
      quotes = grown.quotes.filter(classified)
      self.revealed = revealed
    }

    init(
      media: [String] = [], mediaFrames: [String: [Double]] = [:], reposts: [String] = [], links: [String] = [],
      quotes: [String] = [], revealed: [String] = []
    ) {
      self.media = media
      self.mediaFrames = mediaFrames
      self.reposts = reposts
      self.links = links
      self.quotes = quotes
      self.revealed = revealed
    }
  }
#endif
