import NostrKit

// Debug builds only, like the trace (decision 0002, UX-3 in the real-data mode of the local gate).
#if DEBUG
  extension HomeReplayTrace {
    /// The sync's gaps from `at` on: each `[lowerBound, upperBound]`, in Unix seconds, ascending.
    public struct GapFrame: Codable, Sendable, Equatable {
      public let at: Int64
      public let gaps: [[Int64]]
    }

    /// A gap load the recorder ran after the plan: the gap row tapped (its range, among the sync's gaps then), the
    /// batches the sync's fill stored, why it failed or stalled (`nil`: it loaded what it could), and the sync's gaps
    /// after it. The replay delivers the batches only when the gap row with that lower bound is tapped.
    public struct GapFill: Codable, Sendable, Equatable {
      public let gaps: [[Int64]]
      public let lowerBound: Int64
      public let upperBound: Int64
      public let batches: [[String]]
      public let failure: HomeGapFailure?
      public let gapsAfter: [[Int64]]

      init(_ fill: Fill) {
        gaps = HomeReplayTrace.pairs(fill.gaps)
        lowerBound = fill.range.lowerBound
        upperBound = fill.range.upperBound
        batches = fill.batches.map { $0.map(HomeReplayTrace.json) }
        failure = fill.failure
        gapsAfter = HomeReplayTrace.pairs(fill.gapsAfter)
      }
    }

    /// A gap load with its events parsed (what the recorder records and `decoded()` returns).
    public struct Fill: Sendable {
      public let gaps: [ClosedRange<Int64>]
      public let range: ClosedRange<Int64>
      public let batches: [[Event]]
      public let failure: HomeGapFailure?
      public let gapsAfter: [ClosedRange<Int64>]

      public init(
        gaps: [ClosedRange<Int64>], range: ClosedRange<Int64>, batches: [[Event]], failure: HomeGapFailure?,
        gapsAfter: [ClosedRange<Int64>]
      ) {
        self.gaps = gaps
        self.range = range
        self.batches = batches
        self.failure = failure
        self.gapsAfter = gapsAfter
      }
    }

    /// The most gap frames, gaps in one frame, gap loads, batches of one load and events of one load a trace may hold:
    /// far above what the recorder writes, and small enough that the replay's work stays bounded.
    public static let maximumGapFrames = 4_096
    public static let maximumGaps = 64
    public static let maximumFills = 8
    public static let maximumFillBatches = 256
    public static let maximumFillEvents = 4_000
    /// The times a gap's bounds may take (Unix seconds, from 1970 to 2100).
    public static let gapTimes: ClosedRange<Int64> = 0...4_102_444_800

    static func pairs(_ ranges: [ClosedRange<Int64>]) -> [[Int64]] {
      ranges.map { [$0.lowerBound, $0.upperBound] }
    }

    /// Ranges of pairs `checkGaps()` accepted.
    static func ranges(_ pairs: [[Int64]]) -> [ClosedRange<Int64>] {
      pairs.map { $0[0]...$0[1] }
    }

    /// The gaps the replay shows: gap frames at increasing times from 0 through the duration, and gap loads whose
    /// gaps are well formed, whose row is one of the gaps when it was tapped, with bounded batches. Each gap list holds
    /// at most `maximumGaps` pairs of bounds within `gapTimes`, ascending and apart. Checked before playback, so a gap
    /// out of bounds is the seed's set-up problem, never a trap.
    public func checkGaps() throws(DecodingError) {
      guard gapFrames.count <= Self.maximumGapFrames else {
        throw .gapFrame(index: gapFrames.count, "more than \(Self.maximumGapFrames) gap frames")
      }
      var previous: Int64 = -1
      for (index, frame) in gapFrames.enumerated() {
        guard frame.at > previous, frame.at <= duration else { throw .gapFrame(index: index, "at \(frame.at)") }
        previous = frame.at
        if let problem = Self.problem(frame.gaps) { throw .gapFrame(index: index, problem) }
      }
      guard fills.count <= Self.maximumFills else {
        throw .fill(index: fills.count, "more than \(Self.maximumFills) gap loads")
      }
      for (index, fill) in fills.enumerated() {
        if let problem = Self.problem(fill) { throw .fill(index: index, problem) }
      }
    }

    private static func problem(_ fill: GapFill) -> String? {
      if let problem = problem(fill.gaps) ?? problem(fill.gapsAfter) { return problem }
      guard fill.gaps.contains([fill.lowerBound, fill.upperBound]) else {
        return "its row \(fill.lowerBound)...\(fill.upperBound) is not among the gaps"
      }
      guard fill.batches.count <= maximumFillBatches,
        fill.batches.reduce(0, { $0 + $1.count }) <= maximumFillEvents
      else { return "more than \(maximumFillBatches) batches or \(maximumFillEvents) events" }
      return nil
    }

    /// Why a list of gaps is out of bounds, or `nil`.
    private static func problem(_ gaps: [[Int64]]) -> String? {
      guard gaps.count <= maximumGaps else { return "more than \(maximumGaps) gaps" }
      var previous: Int64?
      for pair in gaps {
        guard pair.count == 2, gapTimes.contains(pair[0]), gapTimes.contains(pair[1]), pair[0] <= pair[1] else {
          return "gap \(pair) is not a pair of bounds in order"
        }
        if let previous, pair[0] <= previous { return "gap \(pair) is not after the gap before it" }
        previous = pair[1]
      }
      return nil
    }

    /// The gap loads with their events parsed; an event outside its load's range is an error.
    func decodedFills() throws(DecodingError) -> [Fill] {
      var decoded: [Fill] = []
      for (index, fill) in fills.enumerated() {
        let range = fill.lowerBound...fill.upperBound
        var batches: [[Event]] = []
        for batch in fill.batches {
          let events = try Self.parse(batch)
          if let outside = events.first(where: { !range.contains($0.createdAt) }) {
            throw .fill(index: index, "event \(outside.id.hex.prefix(16)) at \(outside.createdAt) is outside the gap")
          }
          batches.append(events)
        }
        decoded.append(
          Fill(
            gaps: Self.ranges(fill.gaps), range: range, batches: batches, failure: fill.failure,
            gapsAfter: Self.ranges(fill.gapsAfter)))
      }
      return decoded
    }
  }
#endif
