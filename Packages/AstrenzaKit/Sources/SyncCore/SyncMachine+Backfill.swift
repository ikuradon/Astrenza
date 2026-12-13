import AstrenzaCore
import NostrKit
import RelayCore

/// The automatic backfill of one return (decision 0002, "Backfill after an absence"): after the resume of a start or of
/// the app coming to the foreground, the gap rows of the day before the return are loaded newest first, as gap fills,
/// on a path that is not metered and outside mobile data mode, until `SyncConfig.backfillPosts` events are stored.
public struct Backfill: Hashable, Sendable {
  /// When the app returned (Unix seconds): the backfill loads only what is older.
  public let returned: Int64
  /// The oldest second it loads: `SyncConfig.backfillReach` before the return, never before `reachStart`.
  public let floor: Int64
  /// The gap fill number its ranges carry (`SyncMachine.fills`), taken when it first pages.
  public internal(set) var fill: Int?
  /// The events its ranges brought and the store wrote, each once (a note read from two relays counts once).
  public internal(set) var brought: Set<EventID> = []
  /// How many (`SyncConfig.backfillPosts` bounds it).
  public var stored: Int { brought.count }
  /// The range it pages now.
  public internal(set) var running: ClosedRange<Int64>?
  /// The ranges it paged to their end: not paged again for this return, so a gap a relay cannot fill is not asked for
  /// over and over.
  public internal(set) var tried: [ClosedRange<Int64>] = []
}

extension SyncMachine {
  /// The backfill may page: the path is up and not metered, mobile data mode is off and the app is in the foreground.
  public var backfillMayPage: Bool { pathAvailable && foreground && !meteredPath && !mobileData }

  /// The automatic backfill pages now.
  public var isBackfilling: Bool { backfill?.fill.map(isFilling) ?? false }

  /// A start or the app coming to the foreground: a new return, whose backfill replaces the last one.
  mutating func armBackfill() {
    guard config.backfillPosts > 0 else {
      backfill = nil
      return
    }
    backfill = Backfill(returned: unixNow, floor: max(reachStart, unixNow - config.backfillReach))
  }

  /// What the app tells the backfill: whether the path is metered, and the gap rows on screen.
  mutating func noteForBackfill(_ input: SyncInput) {
    switch input {
    case .meteredPath(let metered): meteredPath = metered
    case .gapsOnScreen(let ranges): gapsOnScreen = ranges
    default: break
    }
  }

  /// After every input: the backfill gives way while it may not page, to a gap the user loads and to a pull, stops at
  /// its bound, and otherwise loads the newest gap left once no resume and no fill the user asked for runs.
  mutating func stepBackfill(after input: SyncInput, _ output: inout [SyncCommand]) {
    guard let backfill else { return }
    if isBackfilling {
      whileBackfilling(after: input, &output)
      return
    }
    if let running = backfill.running {
      // Paused by the background or a lost path: the range is loaded again when the backfill may page.
      if !backfillMayPage { self.backfill?.tried.removeAll { $0 == running } }
      self.backfill?.running = nil
    }
    guard backfill.stored < config.backfillPosts else {
      self.backfill = nil
      return
    }
    switch input {
    // Events and messages heard neither end a fill nor change a gap; a gap the user loads or a pull goes first.
    case .events, .heard, .streamServed, .streamInterrupted, .fillGap, .resume: return
    default: break
    }
    guard backfillMayPage, retention == .idle, !isResuming, !isFillingGap else { return }
    startBackfill(&output)
  }

  /// The backfill pages: it gives way to a gap the user loads, a pull, a metered path or mobile data mode (and loads
  /// the range again later), and stops for good at its bound.
  private mutating func whileBackfilling(after input: SyncInput, _ output: inout [SyncCommand]) {
    switch input {
    case .fillGap, .resume: stopBackfill(again: true, &output)
    case _ where !backfillMayPage: stopBackfill(again: true, &output)
    case _ where (backfill?.stored ?? 0) >= config.backfillPosts:
      stopBackfill(again: false, &output)
      backfill = nil
    default: break
    }
  }

  /// Loads the newest gap left, or ends the backfill when none is left but those on screen.
  private mutating func startBackfill(_ output: inout [SyncCommand]) {
    while let backfill {
      let (next, onScreen) = nextBackfillRange(backfill)
      guard let next else {
        // Gaps on screen wait until they leave it; with none, the return is loaded.
        if !onScreen { self.backfill = nil }
        return
      }
      let fill = backfill.fill ?? fills + 1
      if backfill.fill == nil {
        fills = fill
        self.backfill?.fill = fill
      }
      self.backfill?.tried.append(next)
      fillGap(next, as: fill, over: askedCoverage, &output)
      if isFilling(fill) {
        self.backfill?.running = next
        return
      }
    }
  }

  /// The newest part of a gap row between the floor and the return that was not tried and whose row is not on screen,
  /// and whether a row on screen was passed over.
  private func nextBackfillRange(_ backfill: Backfill) -> (ClosedRange<Int64>?, onScreen: Bool) {
    var onScreen = false
    for row in homeGaps(unixNow: unixNow, over: askedCoverage).rows.reversed()
    where row.upperBound >= backfill.floor && row.lowerBound < backfill.returned {
      let range = max(row.lowerBound, backfill.floor)...min(row.upperBound, backfill.returned - 1)
      guard !backfill.tried.contains(where: { $0.overlaps(range) }) else { continue }
      guard !gapsOnScreen.contains(where: { $0.overlaps(row) }) else {
        onScreen = true
        continue
      }
      return (range, onScreen)
    }
    return (nil, onScreen)
  }

  /// The coverage the machine asked the shell to record, confirmed or not: a resume's pages are confirmed only after
  /// the input that ended them, where the backfill may start. A write that failed is not loaded again by this return's
  /// backfill; its gap row stays.
  var askedCoverage: CoverageSnapshot {
    var asked = knownCoverage
    for interval in unconfirmedPaged { asked.record(interval) }
    return asked
  }

  /// Stops the backfill's ranges (they record what their pages fetched). `again`: the range is loaded again once the
  /// backfill may page and nothing else runs.
  private mutating func stopBackfill(again: Bool, _ output: inout [SyncCommand]) {
    guard let backfill, let fill = backfill.fill else { return }
    if again, let running = backfill.running { self.backfill?.tried.removeAll { $0 == running } }
    self.backfill?.running = nil
    // A range or held plan that also pages a gap the user loads keeps paging for it.
    for index in held.indices where held[index].fills.count > 1 { held[index].fills.removeAll { $0 == fill } }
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
