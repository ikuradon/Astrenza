import AstrenzaCore
import NostrKit
import RelayCore

/// One absence of this machine (decision 0002, "Backfill after an absence"): the seconds between the previous return
/// (none at a start) and this one, within `SyncConfig.backfillReach` of this return. The backfill stores at most
/// `SyncConfig.backfillPosts` events of its seconds, whichever return loads them; a later return loads only its part
/// inside that return's reach.
public struct Absence: Hashable, Sendable {
  /// The return that ended it (Unix seconds).
  public let returned: Int64
  /// Its oldest second: the previous return, `SyncConfig.backfillReach` before this one or `reachStart`, the latest.
  public let floor: Int64
  /// The events of its seconds the backfill's ranges brought and the store wrote, each once (a note read from two
  /// relays counts once).
  public internal(set) var brought: Set<EventID> = []
  /// How many (`SyncConfig.backfillPosts` bounds it).
  public var stored: Int { brought.count }
  /// Its seconds.
  public var span: ClosedRange<Int64> { floor...(returned - 1) }
}

/// The automatic backfill of one return (decision 0002, "Backfill after an absence"): after the resume of a start or of
/// the app coming to the foreground, the gap rows of the absences that have not reached their bound are loaded newest
/// first, as gap fills, on a path that is not metered and outside mobile data mode.
public struct Backfill: Hashable, Sendable {
  /// When the app returned (Unix seconds).
  public let returned: Int64
  /// The gap fill number its ranges carry (`SyncMachine.fills`), taken when it first pages.
  public internal(set) var fill: Int?
  /// The range it pages now, inside one absence.
  public internal(set) var running: ClosedRange<Int64>?
  /// The ranges it paged to their end: not paged again for this return, so a gap a relay cannot fill is not asked for
  /// over and over.
  public internal(set) var tried: [ClosedRange<Int64>] = []
  /// A range of the running one ended because the plan moved its authors or its relay cannot serve: the range is
  /// loaded again after the new plan's resume.
  var again = false
}

/// What the app last filled by itself, for the relay diagnostics: the absences forget their counts when a return is
/// done.
public struct OwnFill: Hashable, Sendable {
  /// The return after which it did (Unix seconds).
  public let returned: Int64
  /// None: nothing was missing.
  public internal(set) var posts = 0
  /// From the oldest to the newest of them.
  public internal(set) var times: ClosedRange<Int64>?

  public init(returned: Int64, posts: Int = 0, times: ClosedRange<Int64>? = nil) {
    (self.returned, self.posts, self.times) = (returned, posts, times)
  }

  mutating func add(_ post: Event) {
    posts += 1
    let second = post.createdAt
    times = min(times?.lowerBound ?? second, second)...max(times?.upperBound ?? second, second)
  }
}

extension SyncMachine {
  /// The backfill may page: the path is up and not metered, mobile data mode is off and the app is in the foreground.
  public var backfillMayPage: Bool { pathAvailable && foreground && !meteredPath && !mobileData }

  /// The automatic backfill pages now.
  public var isBackfilling: Bool { backfill?.fill.map(isFilling) ?? false }

  /// A start or the app coming to the foreground: a new return, whose backfill replaces the last one. Its absence gets
  /// its own bound; the earlier absences keep what is left of theirs, and one that ended a day or more before this
  /// return is dropped (a return loads nothing older than its reach).
  mutating func armBackfill() {
    // A failed coverage write keeps its range out of the backfill of one return only.
    unconfirmedPaged = []
    guard config.backfillPosts > 0 else {
      backfill = nil
      absences = []
      return
    }
    let floor = max(reachStart, unixNow - config.backfillReach, lastReturn ?? .min)
    lastReturn = unixNow
    absences.removeAll { $0.returned <= unixNow - config.backfillReach }
    if floor < unixNow { absences.insert(Absence(returned: unixNow, floor: floor), at: 0) }
    backfill = absences.isEmpty ? nil : Backfill(returned: unixNow)
  }

  /// What the app tells the backfill: whether the path is metered, and the gap rows on screen.
  mutating func noteForBackfill(_ input: SyncInput) {
    switch input {
    case .meteredPath(let metered): meteredPath = metered
    case .gapsOnScreen(let ranges): gapsOnScreen = ranges
    default: break
    }
  }

  /// After every input: the backfill gives way while it may not page, to a gap the user loads, to a slice of the end and
  /// to a pull, stops an absence at its bound, and otherwise loads the newest gap left once no resume, no fill the user
  /// asked for and no slice runs.
  mutating func stepBackfill(after input: SyncInput, _ output: inout [SyncCommand]) {
    guard backfill != nil else { return }
    if isBackfilling {
      guard whileBackfilling(after: input, &output) else { return }
    } else if let running = backfill?.running {
      // Paused by the background or a lost path, or moved by a new plan: the range is loaded again later.
      if !backfillMayPage || backfill?.again == true { backfill?.tried.removeAll { $0 == running } }
      backfill?.running = nil
      backfill?.again = false
    }
    absences.removeAll { $0.stored >= config.backfillPosts }
    guard !absences.isEmpty else {
      backfill = nil
      return
    }
    switch input {
    // Events and messages heard change no gap (the next range starts on the input that ends the page); a gap the user
    // loads or a pull goes first.
    case .events, .heard, .streamServed, .streamInterrupted, .rateLimited, .requestClosed, .endSliceTaken, .fillGap,
      .resume:
      return
    default: break
    }
    guard backfillMayPage, retention == .idle, !isResuming, reach.late.isEmpty, !isFillingGap, !isLoadingOlder else {
      return
    }
    startBackfill(&output)
  }

  /// The backfill pages: it gives way to a gap the user loads, a pull, a metered path or mobile data mode (and loads
  /// the range again later), and stops the range for good when its absence reaches its bound. True after that stop: the
  /// next absence loads from this input, or from the next one when this one is events or a message heard.
  private mutating func whileBackfilling(after input: SyncInput, _ output: inout [SyncCommand]) -> Bool {
    switch input {
    case .fillGap, .resume: stopBackfill(again: true, &output)
    case _ where !backfillMayPage: stopBackfill(again: true, &output)
    case _ where runningAbsenceIsFull:
      stopBackfill(again: false, &output)
      return true
    default: break
    }
    return false
  }

  /// The absence of the running range reached its bound (or ended).
  private var runningAbsenceIsFull: Bool {
    guard let running = backfill?.running else { return false }
    guard let absence = absences.first(where: { $0.span.overlaps(running) }) else { return true }
    return absence.stored >= config.backfillPosts
  }

  /// Counts the events a backfill range brought and the store wrote against the absences their times fall in.
  mutating func countBackfilled(_ events: [Event]) {
    for event in events {
      guard let index = absences.firstIndex(where: { $0.span.contains(event.createdAt) }) else { continue }
      guard absences[index].brought.insert(event.id).inserted, event.kind != 5 else { continue }
      if ownFill?.returned != lastReturn { ownFill = lastReturn.map { OwnFill(returned: $0) } }
      ownFill?.add(event)
    }
  }

  /// A relay stops because the plan moved its authors or it cannot serve: a backfill range it paged or held is loaded
  /// again after the new plan's resume, or the authors moved would keep the gap.
  mutating func backfillRelayStopped(_ relay: RelayURL) {
    guard let fill = backfill?.fill else { return }
    let pages = { (plan: RangePlan) in plan.relay == relay && plan.fills.contains(fill) }
    if held.contains(where: pages) || ranges.values.contains(where: { $0.relay == relay && $0.fills.contains(fill) }) {
      backfill?.again = true
    }
  }

  /// Loads the newest gap left, or ends the backfill when none is left but those on screen.
  private mutating func startBackfill(_ output: inout [SyncCommand]) {
    while let backfill {
      let (next, onScreen) = nextBackfillRange(backfill)
      guard let next else {
        // Gaps on screen wait until they leave it; with none, the return is loaded, and an absence with no gap row
        // left is done (a row whose coverage is not confirmed is left for the next return).
        if !onScreen {
          let rows = homeGaps(unixNow: unixNow).rows
          noteNothingMissing(backfill)
          absences.removeAll { absence in !rows.contains { $0.overlaps(absence.span) } }
          self.backfill = nil
        }
        return
      }
      let fill = backfill.fill ?? fills + 1
      if backfill.fill == nil {
        fills = fill
        self.backfill?.fill = fill
      }
      self.backfill?.tried.append(next)
      fillGap(GapFillRequest(next), as: fill, over: .asked, &output)
      if isFilling(fill) {
        self.backfill?.running = next
        return
      }
    }
  }

  /// A return without a gap in its reach. It leaves what an earlier one filled.
  private mutating func noteNothingMissing(_ backfill: Backfill) {
    guard ownFill == nil else { return }
    let left = homeGaps(unixNow: unixNow, over: askedCoverage).rows
    guard !absences.contains(where: { absence in left.contains { $0.overlaps(absence.span) } }) else { return }
    ownFill = OwnFill(returned: backfill.returned)
  }

  /// The newest part of a gap row inside one absence below its bound and inside this return's reach that was not tried
  /// and whose row is not on screen, and whether a row on screen was passed over.
  private func nextBackfillRange(_ backfill: Backfill) -> (ClosedRange<Int64>?, onScreen: Bool) {
    var onScreen = false
    let reach = backfill.returned - config.backfillReach
    for row in homeGaps(unixNow: unixNow, over: askedCoverage).rows.reversed() {
      for absence in absences where absence.stored < config.backfillPosts {
        // An absence carried over from an earlier return loads only its part inside this return's reach.
        let floor = max(absence.floor, reach)
        guard floor < absence.returned, row.overlaps(floor...(absence.returned - 1)) else { continue }
        let range = max(row.lowerBound, floor)...min(row.upperBound, absence.returned - 1)
        guard !backfill.tried.contains(where: { $0.overlaps(range) }) else { continue }
        guard !gapsOnScreen.contains(where: { $0.overlaps(row) }) else {
          onScreen = true
          continue
        }
        return (range, onScreen)
      }
    }
    return (nil, onScreen)
  }

  /// The coverage the machine asked the shell to record, confirmed or not: a resume's pages are confirmed only after
  /// the input that ended them, where the backfill may start. A write that failed is not loaded again by this return's
  /// backfill; its gap row stays.
  var askedCoverage: CoverageSnapshot {
    recorder.asked
  }

  /// Stops the backfill's ranges (they record what their pages fetched). `again`: the range is loaded again once the
  /// backfill may page and nothing else runs.
  mutating func stopBackfill(again: Bool, _ output: inout [SyncCommand]) {
    guard let backfill, let fill = backfill.fill else { return }
    if again, let running = backfill.running { self.backfill?.tried.removeAll { $0 == running } }
    self.backfill?.running = nil
    // A replan's mark belongs to the range stopped here, not to the next one.
    self.backfill?.again = false
    // A range or held plan that also pages a gap the user loads keeps paging for it.
    for index in held.indices where held[index].fills.count > 1 { held[index].fills.removeAll { $0 == fill } }
    leaveQueues(fill)
    dropHeld(.backfillStopped, &output) { $0.fills == [fill] }
    for id in ranges.keys.sorted() {
      guard let range = ranges[id], range.fills.contains(fill) else { continue }
      if range.fills == [fill] {
        end(id, .stopped(.backfillStopped), &output)
      } else {
        ranges[id]?.fills.removeAll { $0 == fill }
      }
    }
  }
}
