import AstrenzaCore

/// Where the end of the home timeline stands in asking the relays for older posts, and which slice it asks next
/// (decision 0002, "End slices"): one per home list; a rebuilt list starts a new one. The list reads the store first
/// and asks for a slice only when the store has nothing left above the end's floor; nearness to the end is the list's.
///
/// - Each slice is `[max(T − span, L), T]`: T is the second of the lowest post shown for the first slice (that second
///   is asked again), and the second below `askedDownTo` after it, so every slice ends strictly below the last and none
///   repeats: `askedDownTo` moves to a slice's lower end whatever its relays brought (posts, nothing, holes, a cut), and
///   stays for a failed slice and one that asked nobody. L is the second of the 100th stored post below T, when the
///   store holds 100 within the span strictly below T. A slice also takes what is missing above its T at the list's end
///   when the list says so (`missing`), as much of it as a day holds: its lower end stays where it is. A slice whose lower end is the oldest second a slice asks
///   (`EndSliceRequest.oldest`) ends the loader there (`reachedOldest`), a stop that is no failure.
/// - The span starts at an hour, doubles after a slice with fewer than `fewPosts` posts, halves after a cut one, at most
///   a day.
/// - The empty run: an asked slice that holds no post adds its length, with or without holes, and a slice with a post
///   ends the run. Once the run reaches a day the loader stops (`stopped`), with whether any slice of the run had a
///   hole; a tap asks the next slice, and one with posts lets the loader go on by itself.
/// - A list that shows few of the posts (`emptySlices`) stops after that many slices in a row without one it shows, a
///   day or not, and a tap goes on for as many again.
/// - A search's list (`ofSearch`) asks for a day first, then for four times as much, up to a year: a word can be rare,
///   and an answer brings only what has it.
/// - A slice no relay answered (`failed`), one that waits for a back-off, the path, the foreground, a tap or relays
///   other work kept busy, and one with no relay to ask leave the position and the run as they were.
public struct EndLoader: Hashable, Sendable {
  public enum State: Hashable, Sendable {
    /// It may ask the next slice.
    case idle
    /// A slice runs.
    case asking
    /// The last slice has to send and may not now.
    case waiting(EndWait)
    /// Every relay the last slice needed is in back-off until then (machine time).
    case waitingForBackoff(until: Instant)
    /// A day back with no post: stopped at `emptyBack`, with whether a slice of the run had a hole.
    case stopped(emptyBack: Int64, holes: Bool)
    /// No relay answered the last slice.
    case failed(RangeStop)
    /// The last slice reached the oldest second a slice asks: nothing older is left to ask.
    case reachedOldest
    /// The plan routes no followed author.
    case noRelay
  }

  public private(set) var state = State.idle
  /// The lower end of the last slice that moved it: every second down to here was asked in this run.
  public private(set) var askedDownTo: Int64?
  public private(set) var span: Int64
  /// The seconds of asked slices in a row without a post.
  public private(set) var emptyRun: Int64 = 0
  /// When the last slice ended (`EndSliceResult.endedAt`): one that found its relays busy asks again a pause after.
  public private(set) var lastEnded: Instant?
  /// A slice of the empty run had a hole.
  public private(set) var runHadHole = false
  /// The slices in a row without a post, and how many of them stop the loader; `nil`: a day does.
  private var emptyCount = 0
  private let emptySlices: Int?
  private let spans: ClosedRange<Int64>
  /// A slice with few posts makes the span so many times as long.
  private let growth: Int64
  #if DEBUG
    var mutant: EndSliceMutant?
  #endif

  /// A slice's span: an hour to a day.
  public static let spans: ClosedRange<Int64> = 3600...EndSliceRequest.longest
  /// Of a search: a day to a year.
  public static let spansOfSearch = EndSliceRequest.longest...EndSliceRequest.longestOfSearch
  /// The empty run that stops the loader: a day.
  public static let emptyStop: Int64 = 86_400
  /// A slice with fewer posts makes the span longer.
  public static let fewPosts = 50
  /// How long after a slice that found its relays busy the loader asks again by itself: the other load is never
  /// waited for, and asking at once would only find it again.
  public static let busyPause = Interval.seconds(30)

  public init(emptySlices: Int? = nil, ofSearch: Bool = false) {
    self.emptySlices = emptySlices
    (spans, growth) = ofSearch ? (Self.spansOfSearch, 4) : (Self.spans, 2)
    span = spans.lowerBound
  }

  /// The user tapped the end row: the slices without a post are counted from here.
  public mutating func tapped() { emptyCount = 0 }

  /// It asks the next slice by itself now: idle, a back-off that ended, a path or foreground that came back, the
  /// pause after relays other work kept busy, or a metered path or mobile data mode that is over (`costly` false).
  /// Relays that cannot serve, a stop, a failure and no relay wait for a tap; at the oldest second it never asks.
  public func asksByItself(now: Instant, pathAvailable: Bool, foreground: Bool, costly: Bool = true) -> Bool {
    switch state {
    case .idle: true
    case .waitingForBackoff(let until): now >= until
    case .waiting(.offline): pathAvailable && foreground
    case .waiting(.background): foreground
    case .waiting(.busy): pathAvailable && foreground && now >= Self.later(lastEnded ?? now, by: Self.busyPause)
    case .waiting(.meteredPath), .waiting(.mobileData): !costly
    case .asking, .waiting(.relaysCannotServe), .stopped, .failed, .noRelay, .reachedOldest: false
    }
  }

  /// The next slice, from the second of the lowest post shown (`lowest`) for the first, and `L` (`hundredth`) when the
  /// store holds 100 posts within the span strictly below `T`. `missing`: the newest second of a gap at the list's end,
  /// which this slice takes along. `tapped`: the user tapped the end row for it. Nil once the oldest second was
  /// asked (`reachedOldest`). Never a trap, whatever the numbers.
  public mutating func nextSlice(
    lowest: Int64, hundredth: Int64? = nil, missing: Int64? = nil, tapped: Bool = false
  ) -> EndSliceRequest? {
    let oldest = EndSliceRequest.oldest
    var through = max(oldest, lowest)
    if let asked = askedDownTo {
      guard asked > oldest else {
        state = .reachedOldest
        return nil
      }
      through = asked - 1
      #if DEBUG
        if mutant == .endSliceRepeatsLowerSecond { through = asked }
      #endif
    }
    #if DEBUG
      if mutant == .endSliceRepeats { through = max(oldest, lowest) }
    #endif
    var lower = max(oldest, through - span)
    if let hundredth, hundredth > lower, hundredth < through { lower = hundredth }
    if let missing, missing > through {
      let (longest, overflow) = lower.addingReportingOverflow(spans.upperBound)
      through = max(through, min(missing, overflow ? .max : longest))
    }
    state = .asking
    return EndSliceRequest(through: through, span: through - lower, tapped: tapped, longest: spans.upperBound)
  }

  /// The slice ended, with the home posts the store holds inside it below the lowest post shown
  /// (`EndSliceResult.posts`, or the list's own count). `stored`: all of those posts, where `posts` are only the ones the
  /// list shows: how much a slice brings is what the next one's span follows, shown or not.
  public mutating func ended(_ result: EndSliceResult, posts: Int, stored: Int? = nil) {
    lastEnded = result.endedAt
    switch result.outcome {
    case .answered(let holes, let cut, let unreachable):
      askedDownTo = result.askedDownTo ?? askedDownTo
      if cut {
        span = max(spans.lowerBound, span / growth)
      } else if stored ?? posts < Self.fewPosts {
        span = min(spans.upperBound, span * growth)
      }
      if posts > 0 {
        (emptyRun, emptyCount) = (0, 0)
        runHadHole = false
        state = .idle
      } else {
        let (run, overflow) = emptyRun.addingReportingOverflow(EndSliceRequest.seconds(in: result.slice))
        emptyRun = overflow ? .max : run
        emptyCount += 1
        runHadHole = runHadHole || holes || unreachable
        var stops = emptySlices.map { emptyCount >= $0 } ?? (emptyRun >= Self.emptyStop)
        #if DEBUG
          stops = stops && mutant != .endNeverStops
        #endif
        state = stops ? .stopped(emptyBack: askedDownTo ?? 0, holes: runHadHole) : .idle
      }
      if let asked = askedDownTo, asked <= EndSliceRequest.oldest { state = .reachedOldest }
    case .failed(let stop): state = .failed(stop)
    case .waitingForBackoff(let until): state = .waitingForBackoff(until: until)
    case .waiting(let wait): state = .waiting(wait)
    case .noRelay: state = .noRelay
    case .syncStopped: state = .idle
    }
  }

  /// `instant + interval`, saturated.
  static func later(_ instant: Instant, by interval: Interval) -> Instant {
    let (sum, overflow) = instant.milliseconds.addingReportingOverflow(interval.milliseconds)
    return Instant(milliseconds: overflow ? (interval.milliseconds > 0 ? .max : .min) : sum)
  }
}
