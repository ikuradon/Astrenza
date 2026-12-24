import AstrenzaCore
import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The gap load exercises of the real-data workload (decision 0002, UX-3): the sync's gaps show as gap rows every
/// frame; a tap loads one through the world's gap fill, and the frames until it ended are checked like every other
/// (the anchored post within 1 pt, no structure change while the list decelerates, no undeclared height change), and
/// also for where every gap row sits. Relay B's outage leaves a gap in the middle of the timeline: each seed loads it
/// with the row at one position (on screen, above the screen, below it, or as the row the list keeps in place, loaded
/// by the source or tapped through the list). A tap through the list picks the end by the half-screen rule (decision
/// 0002, "Gap load"): mid-screen, below the middle, the newer end; as the row kept in place, in the upper half, the
/// older end, whose posts apply in one batch when the load ended, named as the older end's, so that the list keeps the
/// row's lower neighbour where it was (on the seed whose slice lands between the row and the post above it); a quarter
/// down the screen, under the post the list keeps in place, the older end too, whose fill keeps the row's lower
/// neighbour by the upper-half exception, since nothing ends the tap's token before it (decision 0002, "Gap load,
/// Anchoring"). Every
/// seed also loads the gap row at the bottom of the history, first with relay A dropping its connection under the load
/// (the row comes back tappable with a reason), then again.
extension HomeWorkloadSimulation {
  /// Where the gap row is while its load applies.
  enum GapPosition: String, CaseIterable {
    /// Its top at the middle of the screen, tapped through the list: the newer end.
    case onScreen
    /// The row the list keeps in place: its top just below the top of the screen, under the last few points of the
    /// post above it. Its newer end, as the source loads it.
    case anchor
    case above
    case below
    /// Where `anchor` puts it, tapped through the list: the upper half, so the older end.
    case anchorTapped
    /// Its top a quarter down the screen, under the post the list keeps in place, tapped through the list: the older
    /// end, under the upper-half exception.
    case upperHalfTapped

    /// The tap goes through the list, which picks the end by where the row is; else the source loads the newer end.
    var throughList: Bool { self == .onScreen || self == .anchorTapped || self == .upperHalfTapped }
    /// The row is the row the list keeps in place when its load applies.
    var isKept: Bool { self == .anchor || self == .anchorTapped }
  }

  /// A gap load the workload asked the world for: the row, how many gap stops the world had logged then, and the end
  /// it loads.
  struct GapLoad {
    let id: TimelineRowID
    let stops: Int
    let end: GapEnd
  }

  /// Hands the sync's gaps to the source when they changed, and ends a load once the world's fill has (what it stored
  /// reached the source in this frame, as the app's feed hands it over before the load ends).
  func followGaps() {
    if let load = gapLoad, !world.isFillingGap {
      gapLoad = nil
      let stops = world.gapStops.stops(since: load.stops)
      let failure = stops.first { $0 != .stalled(.pageBudget) }
      source.gapLoadEnded(
        load.id, failure: failure.map(HomeGapReason.text), gaps: world.gaps, cut: stops.contains(.stalled(.pageBudget)))
    }
    let gaps = world.gaps
    if gaps != shownGaps {
      shownGaps = gaps
      source.showGaps(gaps)
    }
  }

  /// The source's gap row tap, carried out by the world's gap fill.
  func startGapLoad(_ id: TimelineRowID, _ range: ClosedRange<Int64>, end: GapEnd) {
    gapLoad = GapLoad(id: id, stops: world.gapStops.count, end: end)
    gapLoadRanges[id] = range
    world.fillGap(range, end: end)
  }

  /// What a gap row's load changed in `batch`, which the tap asked for: the posts of the range asked for, the row's
  /// removal, and the gap rows the batch inserted or removed whose ranges start inside the range asked for (the gaps
  /// left, which take the row's place) (UX-3: rows below the post being read may move down). Any other gap row is not
  /// the tap's.
  func isGapLoadChange(_ batch: TimelineApplyBatch, _ id: TimelineRowID) -> Bool {
    guard let gap = batch.filledGap, let range = gapLoadRanges[gap] else { return false }
    if id == gap { return true }
    if let lower = HomeGap.lowerBound(of: id) {
      let replaces: Bool = batch.insertedIDs.contains(id) || batch.removedIDs.contains(id)
      return replaces && range.contains(lower)
    }
    guard let post = source.post(id) else { return false }
    return range.contains(post.createdAt)
  }

  /// The gap exercises, after the plan: the middle gap at the seed's position, and the bottom gap (a load that relay
  /// A's drop stalls, then a load).
  func gapExercises() {
    let positions = GapPosition.allCases
    let position = positions[Int(seed % UInt64(positions.count))]
    guard let middle = middleGap() else {
      sim.record(.workloadMissing, "no gap row in the middle of the timeline")
      return
    }
    loadGap(middle, at: position, dropping: false)
    tally.gapPositions.append(position.rawValue)
    guard let bottom = bottomGap() else {
      sim.record(.workloadMissing, "no gap row at the bottom of the timeline")
      return
    }
    let bottomPosition: GapPosition = seed % 2 == 1 ? .onScreen : .below
    loadGap(bottom, at: bottomPosition, dropping: true)
    loadGap(bottom, at: bottomPosition, dropping: false)
  }

  /// The gap row of relay B's outage: below the posts made since, above the history.
  func middleGap() -> TimelineRowID? {
    source.rowIDs.first { HomeGap.lowerBound(of: $0).map { $0 > World.epoch } ?? false }
  }

  private func bottomGap() -> TimelineRowID? {
    source.rowIDs.last { HomeGap.lowerBound(of: $0).map { $0 < World.epoch } ?? false }
  }

  /// Scrolls the gap row to `position`, taps it, and reads still until its load ended. `dropping`: relay A drops its
  /// connection in the frame of the tap (and is reachable half a second later, before the sync's first retry, so it
  /// does not count as degraded), so its part of the load stalls. (Relay B failed three times in its outage: one more
  /// drop would leave it degraded.) A position the list keeps the row at (`isKept`) must have the row as the row kept
  /// when its load's first batch applies.
  private func loadGap(_ id: TimelineRowID, at position: GapPosition, dropping: Bool) {
    guard source.index(of: id) != nil else { return }
    sim.begin("gap-\(position.rawValue)-scroll", moving: true)
    scroll(id, to: position)
    sim.begin("gap-\(position.rawValue)", moving: false)
    frame {
      if position.throughList { sim.controller.loadRowTapped(id) } else { source.loadGap(id) }
      if dropping { world.outage(HomeWorldPlan.relays[0]) }
    }
    guard let started = gapLoad else {
      sim.record(.gapLoadMissed, "\(id.rawValue): the tap started no load")
      return
    }
    let older: Bool = started.end != .newer
    if position.throughList { checkTapEnd(id, older: older, at: position) }
    tally.gapLoads += 1
    let applied: AppliedGapLoad? = awaitGapLoad(of: id, dropping: dropping)
    if position.isKept, !dropping { checkKept(id, applied, older: older, at: position) }
    if position == .upperHalfTapped { checkException(id, applied) }
    frames(10)
    checkGapLoadEnd(id, dropping: dropping)
    if dropping { awaitRelayA() }
  }

  /// Frames until the load of gap row `id` ended (relay A reachable again ten frames in when it dropped); the first
  /// batch that filled the row.
  private func awaitGapLoad(of id: TimelineRowID, dropping: Bool) -> AppliedGapLoad? {
    var waited = 0
    var applied: AppliedGapLoad?
    let lower: Int64 = HomeGap.lowerBound(of: id) ?? 0
    while gapLoad != nil || source.loadingGaps[lower] != nil || (dropping && waited <= 10), waited < 3_000 {
      let frameApplied: AppliedGapLoad? = frameApplyingLoad(of: id)
      if applied == nil { applied = frameApplied }
      waited += 1
      if dropping, waited == 10 { world.reachable(HomeWorldPlan.relays[0]) }
    }
    return applied
  }

  /// The first batch that filled a gap row in a frame: the row the list kept in place before it, the rows right above
  /// and right below the filled row then (the latter with where it was), and the batch.
  struct AppliedGapLoad {
    let kept: TimelineRowID?
    let above: TimelineRowID?
    let neighbour: (id: TimelineRowID, offset: CGFloat)?
    let batch: TimelineApplyBatch

    /// The posts the batch inserted between the row that was right above the filled row and its lower neighbour:
    /// what keeping the row above instead of the neighbour moves the neighbour by.
    var insertedBetween: Int {
      guard let above, let neighbour, let top = batch.rowIDs.firstIndex(of: above),
        let bottom = batch.rowIDs.firstIndex(of: neighbour.id), top < bottom
      else { return 0 }
      let inserted: Set<TimelineRowID> = Set(batch.insertedIDs)
      return batch.rowIDs[(top + 1)..<bottom].filter { inserted.contains($0) }.count
    }
  }

  /// One frame; when a batch filled row `id` in it, what the list kept before that batch (`AppliedGapLoad`).
  private func frameApplyingLoad(of id: TimelineRowID) -> AppliedGapLoad? {
    let fills: Int = gapFillBatches
    let kept: TimelineRowID? = sim.controller.compensationReference()?.id
    let above: TimelineRowID? = source.index(of: id).flatMap { $0 > 0 ? source.rowIDs[$0 - 1] : nil }
    let neighbour: (id: TimelineRowID, offset: CGFloat)? = lowerNeighbour(of: id)
    frame()
    guard gapFillBatches != fills, let batch = lastGapFill, batch.filledGaps.contains(id) else { return nil }
    return AppliedGapLoad(kept: kept, above: above, neighbour: neighbour, batch: batch)
  }

  /// The load of gap row `id`, at a position the list keeps it at, applied with the row as the row kept (the
  /// exercise's precondition, recorded as missing when it did not hold). For the older end, also: some of its posts
  /// landed between the row above and the lower neighbour (else keeping the row above would move nothing, as when the
  /// slice's posts all sort above posts another relay already showed inside the gap's range); its batch names the
  /// older end; and the lower neighbour stayed, measured directly, since the simulation's judge follows the end the
  /// batch names.
  private func checkKept(_ id: TimelineRowID, _ applied: AppliedGapLoad?, older: Bool, at position: GapPosition) {
    let end: String = older ? "older" : "newer"
    let exercise: String = "gap-\(position.rawValue)"
    guard let applied, applied.kept == id else {
      let kept: String = applied?.kept?.rawValue ?? "nothing"
      let detail: String = "\(id.rawValue)'s \(end) end applied with \(kept) as the row kept, not the gap row"
      sim.record(.workloadMissing, "\(exercise): \(detail)")
      return
    }
    guard older else {
      tally.gapAnchoredEnds.append(end)
      return
    }
    guard applied.insertedBetween > 0 else {
      sim.record(.workloadMissing, "\(exercise): no post of \(id.rawValue)'s older end landed below the row above it")
      return
    }
    tally.gapAnchoredEnds.append(end)
    if applied.batch.end(of: id) != .older {
      sim.record(.gapLoadMissed, "\(id.rawValue): the batch that applied its older end names the newer end")
    }
    checkStayed(applied.neighbour)
  }

  /// The older end of gap row `id` tapped a quarter down the screen, read right after the frame that applied its fill:
  /// the row was not the row the list kept in place before that frame, and the fill's batch carried the tap's token
  /// and named the older end (the exercise's preconditions, recorded as missing when they did not hold); the row's lower
  /// neighbour stayed within 1 pt.
  private func checkException(_ id: TimelineRowID, _ applied: AppliedGapLoad?) {
    guard let applied, applied.kept != id, applied.neighbour != nil else {
      sim.record(.workloadMissing, "gap-upperHalfTapped: \(id.rawValue) was the row kept, or had no lower neighbour")
      return
    }
    guard applied.batch.tapToken != nil, applied.batch.tapTokenRow == id, applied.batch.end(of: id) == .older else {
      sim.record(.workloadMissing, "gap-upperHalfTapped: \(id.rawValue)'s fill carried no token")
      return
    }
    tally.gapExceptions += 1
    checkStayed(applied.neighbour)
  }

  /// Relay A resumes once its connection is open again; what it brings settles first.
  private func awaitRelayA() {
    var reconnecting = 0
    while world.link(HomeWorldPlan.relays[0]) != .open, reconnecting < 1_200 {
      frame()
      reconnecting += 1
    }
    if world.link(HomeWorldPlan.relays[0]) != .open { sim.record(.workloadMissing, "relay A did not reconnect") }
    frames(120)
  }

  /// The row right below row `id`, and its top minus the ruler now.
  private func lowerNeighbour(of id: TimelineRowID) -> (id: TimelineRowID, offset: CGFloat)? {
    guard let index = source.index(of: id), index + 1 < source.rowIDs.count else { return nil }
    let below = source.rowIDs[index + 1]
    return sim.offset(of: below).map { (id: below, offset: $0) }
  }

  /// The lower neighbour of a gap row kept in place stayed through its older end's batch.
  private func checkStayed(_ neighbour: (id: TimelineRowID, offset: CGFloat)?) {
    guard let neighbour, let after = sim.offset(of: neighbour.id) else { return }
    let moved = after - neighbour.offset
    guard abs(moved) > ContainerSimulation.threshold else { return }
    sim.record(.anchorMoved, "\(neighbour.id.rawValue) below the older end's gap row moved \(moved) pt")
  }

  /// A tap through the list loaded the end its place names: the newer end mid-screen (the row's top at the middle),
  /// the older end as the row kept in place.
  private func checkTapEnd(_ id: TimelineRowID, older: Bool, at position: GapPosition) {
    let end: String = older ? "older" : "newer"
    tally.gapTapEnds.append(end)
    if older != (position == .anchorTapped || position == .upperHalfTapped) {
      sim.record(.gapLoadMissed, "\(id.rawValue) at \(position.rawValue) loaded the \(end) end")
    }
  }

  /// After the load: the row is gone (or, as the last row, shows its range loaded), or tappable again (with a reason
  /// after a stalled load).
  private func checkGapLoadEnd(_ id: TimelineRowID, dropping: Bool) {
    guard let model = source.row(id) else {
      tally.gapRowsClosed += 1
      return
    }
    guard case .homeGap(let gap) = model.content else { return }
    switch gap.load {
    case .loading: sim.record(.gapLoadMissed, "\(id.rawValue) still loading")
    case .failed: tally.gapFailures += 1
    case .loaded: tally.gapRowsClosed += 1
    case .unreachable, .relaysUnreachable:
      if dropping { sim.record(.gapLoadMissed, "\(id.rawValue): a load relay A's drop stalled shows no reason") }
      tally.gapRowsClosed += 1
    case .idle:
      if dropping { sim.record(.gapLoadMissed, "\(id.rawValue): a load relay A's drop stalled shows no reason") }
    }
  }

  /// Moves the content in finger frames until the gap row is at `position` (rows measured on the way can move it).
  func scroll(_ id: TimelineRowID, to position: GapPosition) {
    let view = sim.collectionView
    for _ in 0..<80 {
      guard let index = sim.controller.indexByID[id], index < sim.controller.layout.count else { return }
      let top = sim.controller.layout.top(of: index)
      let height = sim.controller.layout.heights[index]
      let ruler = sim.controller.rulerY
      let visible = view.bounds.height - view.adjustedContentInset.top - view.adjustedContentInset.bottom
      let target: CGFloat =
        switch position {
        case .onScreen: top - visible / 2
        case .anchor, .anchorTapped: top - 10
        case .upperHalfTapped: top - visible / 4
        case .above: top + height + 300
        case .below: top - visible - 300
        }
      let delta = (target - ruler).rounded()
      guard abs(delta) >= 1 else { return }
      let step = max(-600, min(600, delta))
      let before = view.contentOffset.y
      frame(scroll: step)
      if view.contentOffset.y == before { return }
    }
  }

  /// Every gap row sits below the posts of its range and above older posts (UX-3).
  func checkGapPlacement() {
    let ids = source.rowIDs
    for (index, id) in ids.enumerated() {
      guard let lower = HomeGap.lowerBound(of: id) else { continue }
      let above = ids[..<index].compactMap { source.post($0) }.last
      let below = ids[(index + 1)...].compactMap { source.post($0) }.first
      if let above, above.createdAt < lower {
        sim.record(.gapMisplaced, "\(id.rawValue) below \(above.id.hex.prefix(8)) at \(above.createdAt)")
      }
      if let below, below.createdAt >= lower {
        sim.record(.gapMisplaced, "\(id.rawValue) above \(below.id.hex.prefix(8)) at \(below.createdAt)")
      }
    }
  }
}
