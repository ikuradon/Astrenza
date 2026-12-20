import AstrenzaCore
import RelayCore

/// One slice of time at the end of the home timeline, asked of the relays (decision 0002, "End slices"):
/// `[through − span, through]`, `through` included (the first slice's `through` is the second of the lowest post shown,
/// so the posts sharing it below that post are asked again; every later slice's is the previous slice's lower end).
public struct EndSliceRequest: Hashable, Sendable {
  public var through: Int64
  public var span: Int64
  /// The user tapped the end row for it: on a metered path or in mobile data mode only a tapped slice sends.
  public var tapped: Bool

  /// The longest slice: a day.
  public static let longest: Int64 = 86_400

  public init(through: Int64, span: Int64, tapped: Bool = false) {
    self.through = through
    self.span = span
    self.tapped = tapped
  }

  /// The seconds it asks at `unixNow`: never above now or below 0, at most `longest` plus its upper second.
  public func slice(unixNow: Int64) -> ClosedRange<Int64> {
    let upper = max(0, min(through, unixNow))
    let span = min(max(span, 0), Self.longest)
    return max(0, upper - span)...upper
  }
}

/// Why a slice that has to ask the relays waits (decision 0002, "End slices").
public enum EndWait: Hashable, Sendable {
  /// The path is expensive or constrained, or not known yet: a tap asks one slice.
  case meteredPath
  /// Mobile data mode is on: a tap asks one slice.
  case mobileData
  /// No network path: it asks once the path is back.
  case offline
  /// The app is in the background: it asks once the app is back.
  case background
}

/// How a slice ended (decision 0002, "End slices").
public enum EndSliceOutcome: Hashable, Sendable {
  /// A relay it asked answered, or nothing had to be asked (its pieces were all covered): the slice is asked, and the
  /// next starts at its lower end. `holes`: an author the plan reads is still missing somewhere in it (a relay failed,
  /// or was in back-off); `cut`: a relay stopped on its page budget or time, so more remains below what it brought.
  case answered(holes: Bool, cut: Bool)
  /// Every relay it asked refused, closed, timed out or could not connect: nothing below was learned (the first stop).
  case failed(RangeStop)
  /// It has to ask a relay, and every relay it needs is in back-off: it sent nothing, until the earliest back-off ends.
  case waitingForBackoff(until: Instant)
  /// It has to ask a relay and may not now; it sent nothing, or its requests were stopped by the path or the background.
  case waiting(EndWait)
  /// The plan routes no followed author: there is no relay to ask.
  case noRelay
  /// The sync stopped before the slice ended: nothing it says counts.
  case syncStopped
}

/// What a slice did (`Sync.loadOlder(through:span:tapped:)`).
public struct EndSliceResult: Hashable, Sendable {
  /// The seconds it was asked for.
  public var slice: ClosedRange<Int64>
  public var outcome: EndSliceOutcome
  /// The slice's lower end when it moved the end's position (`answered`); nil when the position stays where it was
  /// (a failed slice, one that waits or asked nobody).
  public var askedDownTo: Int64?
  /// It sent a request.
  public var sent: Bool
  /// The home posts the store holds inside the slice after it, counted up to `EndLoader.fewPosts` (the shell reads them
  /// from the store; a machine leaves 0).
  public var posts: Int
  /// The number of the empty batch that marks the end of what the slice stored (`Sync.storedEventsCountingMarks()`).
  public var mark: Int

  public init(
    slice: ClosedRange<Int64>, outcome: EndSliceOutcome, askedDownTo: Int64? = nil, sent: Bool = false, posts: Int = 0,
    mark: Int = 0
  ) {
    self.slice = slice
    self.outcome = outcome
    self.askedDownTo = askedDownTo
    self.sent = sent
    self.posts = posts
    self.mark = mark
  }
}

/// A relay the end's slices leave alone for a while after it closed or rate-limited one of their requests.
public struct EndBackoff: Hashable, Sendable {
  public let until: Instant
  /// Back-offs in a row: each doubles the wait.
  public let strikes: Int

  /// The first wait, doubled per strike, up to `longest`; a `rate-limited` relay's own delay when longer.
  public static let first = Interval.seconds(30)
  public static let longest = Interval.minutes(15)

  static func wait(strikes: Int, relayDelay: Interval?) -> Interval {
    var wait = first
    for _ in 1..<max(1, strikes) where wait < longest { wait = min(wait * 2, longest) }
    return max(wait, relayDelay ?? .zero)
  }
}

/// The end's slices in the sync machine: the relays in back-off, the asked slices (part of the gap report), the slice
/// running and those waiting for it or for a resume, and the results not read yet.
public struct EndSlices: Hashable, Sendable {
  public internal(set) var backoffs: [RelayURL: EndBackoff] = [:]
  /// The slices that moved the end's position, merged: their holes are gap rows (`SyncMachine.homeGaps`).
  public internal(set) var asked: [ClosedRange<Int64>] = []
  /// Slices asked for (`SyncInput.loadOlder`): the number of the last.
  public internal(set) var count = 0
  var running: [RunningSlice] = []
  var waiting: [WaitingSlice] = []
  /// The newest `GapStopLog.limit` results, by number.
  public internal(set) var results: [Int: EndSliceResult] = [:]

  /// A slice runs or waits.
  public var isLoading: Bool { !running.isEmpty || !waiting.isEmpty }

  /// The relay is in back-off at `now`.
  public func backsOff(_ relay: RelayURL, at now: Instant) -> Bool {
    backoffs[relay].map { now < $0.until } ?? false
  }
}

/// A slice asked for, waiting for the running one or for a resume to end.
struct WaitingSlice: Hashable, Sendable {
  let number: Int
  let request: EndSliceRequest
}

/// A slice that pages as a gap fill (its number `fill`) on the relays it asked.
struct RunningSlice: Hashable, Sendable {
  let number: Int
  let slice: ClosedRange<Int64>
  let fill: Int
  /// The relays it queued pieces on.
  let asked: Set<RelayURL>
  /// The relays that answered one of its pages with EOSE.
  var answered: Set<RelayURL> = []
  /// It submitted a request.
  var sent = false
}

/// A broken rule of the end's slices a test switches on (`SyncMachine.endMutant`, `EndLoader.mutant`): what a slice
/// claims and reads, where the end's position moves, and the guardrails (decision 0002, "End slices"). Each must make a
/// test fail. Stored in debug builds only; nothing sets one outside tests.
enum EndSliceMutant: Hashable, Sendable, CaseIterable {
  /// A slice a relay stopped on its budget or time claims the whole slice for that relay's authors.
  case sliceClaimsBelowFetched
  /// The gap report reads the asked slices as a floor: everything from the lowest one to the window is reported.
  case sliceAsFloor
  /// The home floor is the oldest author start, so one author's deep coverage (a profile's) moves it.
  case floorFollowsProfile
  /// The home floor leaves out the authors listed as unreachable, so a relay going down moves it.
  case floorFollowsReachability
  /// Slices start without waiting for the running one, and a slice's pieces on a relay all start at once, its pagers
  /// starting every planned piece.
  case endSlicesInParallel
  /// A relay in back-off is asked.
  case endIgnoresBackoff
  /// The empty run never stops the loader.
  case endNeverStops
  /// Every slice starts at the lowest post's second again.
  case endSliceRepeats
  /// A slice no relay answered counts as an empty one.
  case endFailureAsEmpty
  /// A slice that has to send does not wait for a tap on a metered path or in mobile data mode.
  case endSliceOnMeteredPath
  /// Every slice waits for the path, a covered one too.
  case coveredSliceWaitsOffline
  /// The slice asks the index relays among the plan's.
  case endAsksIndexRelay
  /// A slice that found every relay it needs in back-off counts as an empty one.
  case endBackoffSliceAsEmpty
  /// A slice whose requests the path's drop stopped counts as failed.
  case pathDropAsFailed
}
