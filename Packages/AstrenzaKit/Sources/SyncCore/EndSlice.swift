import AstrenzaCore
import RelayCore

/// One slice of time at the end of the home timeline, asked of the relays (decision 0002, "End slices"):
/// `[through − span, through]`, `through` included (the first slice's `through` is the second of the lowest post shown,
/// so the posts sharing it below that post are asked again; every later slice's is the second below the previous
/// slice's lower end).
public struct EndSliceRequest: Hashable, Sendable {
  public var through: Int64
  public var span: Int64
  /// The user tapped the end row for it: on a metered path or in mobile data mode only a tapped slice sends.
  public var tapped: Bool

  /// The longest it may be.
  public var longest: Int64

  /// The longest slice: a day.
  public static let longest: Int64 = 86_400
  /// Of a search, whose posts can lie far apart: a year.
  public static let longestOfSearch: Int64 = 365 * longest
  /// The oldest second a slice asks: nothing is asked below the Unix epoch.
  public static let oldest: Int64 = 0

  public init(through: Int64, span: Int64, tapped: Bool = false, longest: Int64 = EndSliceRequest.longest) {
    self.through = through
    self.span = span
    self.tapped = tapped
    self.longest = longest
  }

  /// The seconds it asks at `unixNow`: `[through − span, through]` with `through` no lower than `oldest` and the span
  /// at most `longest`, its upper end no later than now. A `through` above now (a post dated in the future) keeps its
  /// lower end, so the slice ends at now and is shorter. Never a trap, whatever the numbers.
  public func slice(unixNow: Int64) -> ClosedRange<Int64> {
    let through = max(Self.oldest, through)
    let span = min(max(span, 0), longest)
    let upper = max(Self.oldest, min(through, unixNow))
    return max(Self.oldest, min(upper, through - span))...upper
  }

  /// The seconds in `range`, saturated.
  static func seconds(in range: ClosedRange<Int64>) -> Int64 {
    let (difference, overflow) = range.upperBound.subtractingReportingOverflow(range.lowerBound)
    return overflow || difference == .max ? .max : difference + 1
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
  /// Every relay it needs cannot serve it now (an AUTH question is open there): a tap asks again.
  case relaysCannotServe
  /// A load the user asked for (a pull or a resume, a tapped gap, a profile) or a retention ran or started on a relay
  /// it needed: it stopped, or did not start, keeping what its answered pages proved. It asks again by itself a while
  /// later (`EndLoader.busyPause`).
  case busy
}

/// How a slice ended (decision 0002, "End slices").
public enum EndSliceOutcome: Hashable, Sendable {
  /// A relay it asked answered, or nothing had to be asked (its pieces were all covered, now or when they were to go
  /// out): the slice is asked, and the next starts below its lower end. `holes`: an author the plan reads is still
  /// missing somewhere in it (a relay failed, was in back-off, or a write of its coverage failed); `cut`: a relay
  /// stopped on its page budget or time, so more remains below what it brought; `unreachable`: an author whose relays
  /// are all down is missing in it, listed and not a hole, so the slice is no proof that it holds every post.
  case answered(holes: Bool, cut: Bool, unreachable: Bool = false)
  /// Every relay it asked refused, closed, timed out or could not connect: nothing below was learned (the first stop).
  case failed(RangeStop)
  /// It has to ask a relay, and every relay it needs is in back-off (or cannot serve it now): it sent nothing, until the
  /// earliest back-off ends.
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
  /// When it ended (machine time): a slice that found its relays busy asks again a while after it.
  public var endedAt: Instant

  public init(
    slice: ClosedRange<Int64>, outcome: EndSliceOutcome, askedDownTo: Int64? = nil, sent: Bool = false, posts: Int = 0,
    mark: Int = 0, endedAt: Instant = .zero
  ) {
    self.slice = slice
    self.outcome = outcome
    self.askedDownTo = askedDownTo
    self.sent = sent
    self.posts = posts
    self.mark = mark
    self.endedAt = endedAt
  }
}

/// A relay the end's slices leave alone for a while after it closed or rate-limited one of their requests.
public struct EndBackoff: Hashable, Sendable {
  public let until: Instant
  /// Back-offs in a row: each doubles the wait.
  public let strikes: Int

  /// The first wait, doubled per strike, up to `longest`; a `rate-limited` relay's own delay when longer, up to
  /// `longestRelayDelay`: a relay's number is untrusted, and one far in the future would leave its authors a hole in
  /// every slice for as long.
  public static let first = Interval.seconds(30)
  public static let longest = Interval.minutes(15)
  public static let longestRelayDelay = Interval.hours(1)

  static func wait(strikes: Int, relayDelay: Interval?) -> Interval {
    var wait = first
    var doublings = strikes > 1 ? strikes - 1 : 0
    while doublings > 0, wait < longest {
      wait = min(wait * 2, longest)
      doublings -= 1
    }
    return max(wait, min(relayDelay ?? .zero, longestRelayDelay))
  }

  /// The back-off after `strikes` in a row from `now`; the end saturates, never wrapping into the past.
  init(strikes: Int, relayDelay: Interval?, now: Instant) {
    let wait = Self.wait(strikes: strikes, relayDelay: relayDelay)
    let (end, overflow) = now.milliseconds.addingReportingOverflow(wait.milliseconds)
    until = Instant(milliseconds: overflow ? .max : end)
    self.strikes = strikes
  }
}

/// The end's slices in the sync machine: the relays in back-off, the asked slices (part of the gap report), the slice
/// running and those waiting for it, and the results not read yet.
public struct EndSlices: Hashable, Sendable {
  public internal(set) var backoffs: [RelayURL: EndBackoff] = [:]
  /// The slices that moved the end's position, merged: their holes are gap rows (`SyncMachine.homeGaps`).
  public internal(set) var asked: [ClosedRange<Int64>] = []
  /// Slices asked for (`SyncInput.loadOlder`): the number of the last.
  public internal(set) var count = 0
  var running: [RunningSlice] = []
  var waiting: [WaitingSlice] = []
  /// The results by number, each kept until the shell took it (`SyncInput.endSliceTaken`): a caller waiting for its
  /// slice never finds it pruned, whatever the others did meanwhile.
  public internal(set) var results: [Int: EndSliceResult] = [:]
  /// The relays a slice is being started on: their live streams wait for its pieces instead of taking the slot back
  /// while the backfill it stops lets go of them.
  var handoff: Set<RelayURL> = []
  /// The relays whose live stream waits for a slice that will page there: started again when no slice waits for them.
  var heldStreams: Set<RelayURL> = []
  /// The page requests of a slice whose range ended while they were out (cancelled), until their end is reported: what
  /// still arrives for them (an event the store did not write, a CLOSED) belongs to the slice.
  var lateRequests: [RequestID: LateSliceRequest] = [:]

  /// A slice runs or waits.
  public var isLoading: Bool { !running.isEmpty || !waiting.isEmpty }
  /// A slice runs or waits, or a stream waits for one.
  var isActive: Bool { isLoading || !handoff.isEmpty || !heldStreams.isEmpty }

  /// The relay is in back-off at `now`.
  public func backsOff(_ relay: RelayURL, at now: Instant) -> Bool {
    backoffs[relay].map { now < $0.until } ?? false
  }
}

/// A slice asked for, waiting for the running one to end.
struct WaitingSlice: Hashable, Sendable {
  let number: Int
  let request: EndSliceRequest
}

/// A slice that pages as a gap fill (its number `fill`) on the relays it asked.
struct RunningSlice: Hashable, Sendable {
  let number: Int
  let slice: ClosedRange<Int64>
  let fill: Int
  /// The user tapped for it: the path's cost or mobile data mode never stops it.
  let tapped: Bool
  /// The relays it queued pieces on.
  let asked: Set<RelayURL>
  /// The relays that answered one of its pages with EOSE.
  var answered: Set<RelayURL> = []
  /// The relays it submitted a request to.
  var sentTo: Set<RelayURL> = []
  /// It was stopped, and ends waiting: the path became costly while it ran untapped, or another load or a retention
  /// started (`busy`).
  var stoppedFor: EndWait?

  init(number: Int, slice: ClosedRange<Int64>, fill: Int, tapped: Bool, asked: Set<RelayURL>) {
    self.number = number
    self.slice = slice
    self.fill = fill
    self.tapped = tapped
    self.asked = asked
  }
}

/// A slice's page request cancelled when its range ended (`EndSlices.lateRequests`).
struct LateSliceRequest: Hashable, Sendable {
  let relay: RelayURL
  /// The slices' fills the range paged for.
  let fills: [Int]
  /// A refusal of it was counted: a CLOSED the transport sent again and the end that reports it are one refusal.
  var refused = false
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
  /// Every later slice starts at the previous slice's lower second, asking it again.
  case endSliceRepeatsLowerSecond
  /// A slice no relay answered counts as an empty one.
  case endFailureAsEmpty
  /// A slice that has to send does not wait for a tap on a metered path or in mobile data mode.
  case endSliceOnMeteredPath
  /// A running slice forgets its tap: the path becoming costly stops a tapped slice too.
  case sliceForgetsItsTap
  /// A slice goes on, or starts, beside a load the user asked for on a relay it needs or beside a retention.
  case sliceWaitsBesideOtherWork
  /// What arrives for a slice's request after its range ended (an event the store did not write, a CLOSED) is dropped.
  case lateReportDropped
  /// A range that starts again on its relay (new limits, a replaced session) forgets the events the relay showed that
  /// the store did not write.
  case failedWriteForgottenOnRestart
  /// A slice that finds every relay it needs in back-off waits until the latest back-off ends, not the earliest.
  case backoffUntilLatest
  /// Every slice waits for the path, a covered one too.
  case coveredSliceWaitsOffline
  /// The slice asks the index relays among the plan's.
  case endAsksIndexRelay
  /// A slice that found every relay it needs in back-off counts as an empty one.
  case endBackoffSliceAsEmpty
  /// A slice whose requests the path's drop stopped counts as failed.
  case pathDropAsFailed
}
