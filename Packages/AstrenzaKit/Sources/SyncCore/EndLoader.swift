import AstrenzaCore

/// Where the end of the home timeline stands in asking the relays for older posts, and which slice it asks next
/// (decision 0002, "End slices"): one per home list, kept over a rebuild of the list. The list reads the store first and
/// asks for a slice only when the store has nothing left above the end's floor; nearness to the end is the list's.
///
/// - Each slice is `[max(T − span, L), T]`: T is the second of the lowest post shown for the first slice (that second
///   is asked again), and `askedDownTo` after it, so a slice never repeats: `askedDownTo` moves to a slice's lower end
///   whatever its relays brought (posts, nothing, holes, a cut), and stays for a failed slice and one that asked
///   nobody. L is the second of the 100th stored post below T, when the store holds 100 within the span.
/// - The span starts at an hour, doubles after a slice with fewer than `fewPosts` posts, halves after a cut one, at most
///   a day.
/// - The empty run: an asked slice that holds no post adds its length, with or without holes, and a slice with a post
///   ends the run. Once the run reaches a day the loader stops (`stopped`), with whether any slice of the run had a
///   hole; a tap asks the next slice, and one with posts lets the loader go on by itself.
/// - A slice no relay answered (`failed`), one that waits for a back-off, the path, the foreground or a tap, and one
///   with no relay to ask leave the position and the run as they were.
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
    /// The plan routes no followed author.
    case noRelay
  }

  public private(set) var state = State.idle
  /// The lower end of the last slice that moved it: every second down to here was asked in this run.
  public private(set) var askedDownTo: Int64?
  public private(set) var span: Int64 = EndLoader.spans.lowerBound
  /// The seconds of asked slices in a row without a post.
  public private(set) var emptyRun: Int64 = 0
  /// A slice of the empty run had a hole.
  public private(set) var runHadHole = false
  #if DEBUG
    var mutant: EndSliceMutant?
  #endif

  /// A slice's span: an hour to a day.
  public static let spans: ClosedRange<Int64> = 3600...86_400
  /// The empty run that stops the loader: a day.
  public static let emptyStop: Int64 = 86_400
  /// A slice with fewer posts doubles the span.
  public static let fewPosts = 50

  public init() {}

  /// It asks the next slice by itself now: idle, a back-off that ended, or a path or foreground that came back. A
  /// metered path, mobile data mode, a stop, a failure and no relay wait for a tap.
  public func asksByItself(now: Instant, pathAvailable: Bool, foreground: Bool) -> Bool {
    switch state {
    case .idle: true
    case .waitingForBackoff(let until): now >= until
    case .waiting(.offline): pathAvailable && foreground
    case .waiting(.background): foreground
    case .asking, .waiting(.meteredPath), .waiting(.mobileData), .stopped, .failed, .noRelay: false
    }
  }

  /// The next slice, from the second of the lowest post shown (`lowest`) for the first, and `L` (`hundredth`) when the
  /// store holds 100 posts within the span below `T`. `tapped`: the user tapped the end row for it.
  public mutating func nextSlice(lowest: Int64, hundredth: Int64? = nil, tapped: Bool = false) -> EndSliceRequest {
    var through = askedDownTo ?? lowest
    #if DEBUG
      if mutant == .endSliceRepeats { through = lowest }
    #endif
    var lower = through - span
    if let hundredth, hundredth > lower, hundredth <= through { lower = hundredth }
    state = .asking
    return EndSliceRequest(through: through, span: through - lower, tapped: tapped)
  }

  /// The slice ended, with the home posts the store holds inside it (`EndSliceResult.posts`, or the list's own count).
  public mutating func ended(_ result: EndSliceResult, posts: Int) {
    switch result.outcome {
    case .answered(let holes, let cut):
      askedDownTo = result.askedDownTo ?? askedDownTo
      if cut {
        span = max(Self.spans.lowerBound, span / 2)
      } else if posts < Self.fewPosts {
        span = min(Self.spans.upperBound, span * 2)
      }
      guard posts == 0 else {
        emptyRun = 0
        runHadHole = false
        state = .idle
        return
      }
      emptyRun += Int64(result.slice.count)
      runHadHole = runHadHole || holes
      var stops = true
      #if DEBUG
        stops = mutant != .endNeverStops
      #endif
      state = stops && emptyRun >= Self.emptyStop ? .stopped(emptyBack: askedDownTo ?? 0, holes: runHadHole) : .idle
    case .failed(let stop): state = .failed(stop)
    case .waitingForBackoff(let until): state = .waitingForBackoff(until: until)
    case .waiting(let wait): state = .waiting(wait)
    case .noRelay: state = .noRelay
    case .syncStopped: state = .idle
    }
  }
}
