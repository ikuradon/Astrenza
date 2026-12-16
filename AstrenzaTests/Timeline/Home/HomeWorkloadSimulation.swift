import AstrenzaCore
import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import ResolverCore
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The real-data timeline workload (decision 0002, M2b-6b; TL-1 on real data): the world loop (fake relays, sessions,
/// the home sync machine, a recording in-memory store) runs a seeded `HomeWorldPlan` in virtual time; what the store
/// inserts feeds the home source (`HomeTimelineSource`, through the materializer) frame by frame; the real container
/// shows it in the frame-stepped simulation while a seeded reader reads, drags, flings and taps the pill. Every frame
/// is checked like the synthetic workload (the anchored post within 1 pt, no height or structure change while the list
/// decelerates except an append below the last row, R11 for late inserts and removals), and also for height changes no
/// batch announced. Each momentum's held top inserts and held growths must apply in one batch when it ends; until a
/// link card's growth and a media box's were held, a slow job (`WorkloadResolvers.parksGrowth`: a page, a single
/// picture without `imeta dim` whose picture changes its box) ends in a fling's coast, so its row grows while the list
/// decelerates. The unread count and "N new" are checked in every frame (UX-2), and two exercises close the
/// run: the unread badge's tap mid-fling (jump to newest), and a relaunch that restores the saved reading position in a
/// new source and container from the same store, the restored post pinned through a top insert and resolves until the
/// reader's first touch.
///
/// The reader's motion is drawn from its own generator, derived from the seed (the plan has another), so neither
/// changes the other.
@MainActor
final class HomeWorkloadSimulation {
  /// Virtual milliseconds of the world per display frame.
  static let worldStep: Int64 = 50

  /// Seeded signed histories are immutable. Each reader still needs its own store, relay world and clock.
  private static var plans: [UInt64: HomeWorldPlan] = [:]

  let seed: UInt64
  var world: HomeWorld
  /// The source and the container shown; the relaunch exercise replaces both.
  private(set) var source: HomeTimelineSource
  private(set) var sim: ContainerSimulation
  private let mutant: CollectionTimelineMutant?
  private let homeMutant: HomeTimelineMutant?
  /// What the container before the relaunch recorded.
  private var retiredViolations: [SimulationViolation] = []
  private var retiredDeviation = 0.0
  private var retiredAnchorRemovals = 0
  /// Frames in which a batch removed the anchored row, in both containers.
  var anchorRemovals: Int { retiredAnchorRemovals + sim.anchorRemovals }
  var motion: SeededRandom
  private(set) var worldTime: Int64 = 0
  /// Frames the reader waits at the start, before the newest removal exercise (timing differs between devices; a test
  /// varies it).
  private let warmUpFrames: Int
  /// The first pill tap removes the row the list keeps in place (`removeAnchoredRows()`).
  let removesAnchorAtPill: Bool
  /// What applied on screen, for the coverage checks and the summary line.
  var tally = Tally()
  /// The gap load the world runs (`HomeWorkloadSimulation+Gaps.swift`), and the gaps the source was last given.
  var gapLoad: GapLoad?
  var shownGaps: [ClosedRange<Int64>] = []
  /// The range each tapped gap row asked to load.
  var gapLoadRanges: [TimelineRowID: ClosedRange<Int64>] = [:]
  /// The resolvers (`HomeWorkloadSimulation+Resolvers.swift`), and whether the list moved at the end of the last frame.
  let resolvers: WorkloadResolvers
  private var movedLastFrame = false
  /// The media layouts the rows showed: which declared changes were a media box's.
  private var mediaKeys = WorkloadMediaKeys()
  /// The list scrolled to a box waiting for a tap in mobile data mode (`followMobileData()`).
  var scrolledToWaitingBox = false
  /// The run ends with the backfill exercise instead of the gap loads (`HomeWorkloadSimulation+Backfill.swift`).
  let backfills: Bool
  /// The backfill's ranges seen paging, and the gap rows on screen at the end of the last frame.
  var backfillRangesSeen: Set<ClosedRange<Int64>> = []
  var gapRowsOnScreen: [ClosedRange<Int64>] = []

  init(
    seed: UInt64, mutant: CollectionTimelineMutant? = nil, homeMutant: HomeTimelineMutant? = nil,
    warmUpFrames: Int = 30, removesAnchorAtPill: Bool = false, backfills: Bool = false, pagesNameNothing: Bool = false
  ) throws {
    self.seed = seed
    self.backfills = backfills
    self.warmUpFrames = warmUpFrames
    self.removesAnchorAtPill = removesAnchorAtPill
    self.mutant = mutant
    self.homeMutant = homeMutant
    motion = SeededRandom(seed: seed).fork(0x6B_0D0F)
    let plan = Self.plans[seed] ?? HomeWorldPlan(seed: seed)
    Self.plans[seed] = plan
    world = HomeWorld(plan: plan)
    resolvers = WorkloadResolvers(seed: seed, lookedUp: plan.lookedUp)
    resolvers.parksGrowth = true
    resolvers.pagesNameNothing = pagesNameNothing
    let home = HomeTimelineSource(
      authors: Set(HomeWorld.follows), diagnosticsName: "home-\(seed)", mutant: homeMutant)
    let first = try HomeStoreReads.firstPage(world.store, authors: HomeWorld.follows)
    home.start(first.events, context: first.context, cut: first.cut)
    source = home
    world.start()
    sim = ContainerSimulation(home: home, seed: seed, mutant: mutant)
    configure()
  }

  func tearDown() {
    sim.tearDown()
    detachResolvers()
  }

  var violations: [SimulationViolation] { retiredViolations + sim.violations + worldViolations }
  private var worldViolations: [SimulationViolation] = []

  // MARK: Run

  /// Only a mutant with its specific violation already recorded may skip the remaining exercises.
  func run(until expected: Set<SimulationViolation.Kind> = []) throws {
    func caught() -> Bool {
      !expected.isEmpty && sim.violations.contains { expected.contains($0.kind) }
    }
    sim.begin("start", moving: false)
    frames(warmUpFrames)
    newestRemovalExercise()
    while worldTime < HomeWorldPlan.duration {
      if caught() { return }
      nextReaderAction()
    }
    if caught() { return }
    sim.begin("settle", moving: false)
    frames(60)
    // The waiting changes apply (a user action), then no row shows a post a stored deletion removed.
    frame(userAction: true) { source.showWaitingChanges() }
    frames(10)
    let deleted = source.rowIDs.filter { Self.isPostRow($0) && source.post($0) == nil }
    if !deleted.isEmpty {
      sim.record(.workloadMissing, "\(deleted.count) deleted posts still shown")
    }
    // Every post the materializer accepted and kept is shown, in its order: no live post was removed or lost.
    let shown = source.rowIDs.filter(Self.isPostRow)
    let accepted = source.materializer.order.map { HomeTimelineSource.rowID($0.id) }
    if shown != accepted {
      sim.record(
        .workloadMissing,
        "\(accepted.count) accepted posts, \(shown.count) shown, \(Set(accepted).subtracting(shown).count) missing")
    }
    if backfills {
      backfillExercise()
    } else {
      gapExercises()
    }
    if caught() { return }
    jumpExercise()
    try relaunchExercise()
    for problem in world.violations {
      worldViolations.append(
        SimulationViolation(frame: sim.frame, phase: "world", kind: .workloadMissing, detail: problem))
    }
  }

  private func nextReaderAction() {
    // One pill tap per seed at least, past the middle of the plan, once something waits or is new.
    if tally.pillTaps == 0, worldTime > HomeWorldPlan.duration / 2,
      source.waitingLateCount > 0 || source.newPostsCount > 0
    {
      tapPill()
      return
    }
    followMobileData()
    switch motion.int64(in: 0...9) {
    case 0...2: read()
    case 3...5: drag()
    case 6...8: fling()
    default: tapPill()
    }
  }

  /// One frame: the world runs one step and the source receives what the store inserted, then the container's frame.
  func frame(scroll: CGFloat = 0, userAction: Bool = false, before: () -> Void = {}) {
    tally.frames += 1
    if source.waitingLateCount > 0 { tally.waitingFrames += 1 }
    // A start in the first frame of a drag, or in the frame a momentum ends, is the scheduler hearing of the change
    // in that frame's tick: only a start while the list moved in the frame before and still moves is judged.
    resolvers.listMoves = movedLastFrame && listMoves
    let startedWhileMoving = resolvers.tally.startedWhileMoving
    sim.step(scroll: clamped(scroll), userAction: userAction) {
      worldTime += Self.worldStep
      answerResolvers()
      let events = world.advance(to: worldTime)
      if !events.isEmpty,
        let context = try? HomeStoreReads.context(
          for: events, in: world.store, hasProfile: { source.materializer.profile($0) != nil })
      {
        source.receive(events, context: context)
      }
      followGaps()
      before()
    }
    movedLastFrame = listMoves
    checkResolverStarts(before: startedWhileMoving)
    checkUnread()
    checkGapPlacement()
    checkBackfillOffScreen()
  }

  /// The user's motion kept inside the content (no bounce: the simulation has none).
  private func clamped(_ delta: CGFloat) -> CGFloat {
    let view = sim.collectionView
    let top = -view.adjustedContentInset.top
    let bottom = max(top, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
    let target = min(max(view.contentOffset.y + delta, top), bottom)
    return (target - view.contentOffset.y).rounded()
  }

  private func read() {
    sim.begin("read", moving: false)
    let count = Int(motion.int64(in: 20...80))
    let exercise = motion.int64(in: 0...1) == 0 ? Int(motion.int64(in: 0...Int64(count / 2))) : nil
    for index in 0..<count {
      frame()
      if index == exercise { deletionExercise() }
    }
  }

  /// The author of a post on screen deletes it, or of a post a waiting late insert brings (R11: the removal waits
  /// while the row is on screen; the waiting insert ends without showing the post).
  private func deletionExercise() {
    let waiting = source.changes.waitingLate.compactMap { waiting -> EventID? in
      if case .insert(let id, _) = waiting.change { return id }
      return nil
    }
    let visible = sim.visibleRows().compactMap { source.post($0.rowID)?.id }
    let candidates = motion.int64(in: 0...1) == 0 && !waiting.isEmpty ? waiting : visible
    guard !candidates.isEmpty else { return }
    let id = candidates[Int(motion.int64(in: 0...Int64(candidates.count - 1)))]
    guard let post = source.materializer.post(id), let signer = HomeWorld.signer(of: post.author) else { return }
    let deletion = signer.sign(
      createdAt: World.epoch + worldTime / 1000 + 3, kind: 5, tags: [["e", id.hex]], content: "exercise")
    world.publish(deletion)
    tally.deletionExercises += 1
  }

  private func drag() {
    sim.begin("drag", moving: true)
    sim.momentum.isTracking = true
    let speed = CGFloat(motion.int64(in: 2...14)) * (motion.int64(in: 0...3) == 0 ? -1 : 1)
    for _ in 0..<Int(motion.int64(in: 10...40)) { frame(scroll: speed) }
    sim.momentum.isTracking = false
    frames(4)
  }

  /// A fling down the list (sometimes up): finger frames, a deterministic deceleration (UIKit's normal rate), and its
  /// end, on its own or by a touch. The top inserts held meanwhile apply in one batch in the frame that ends it.
  private func fling() {
    sim.begin("fling", moving: true)
    let direction: Double = motion.int64(in: 0...3) == 0 ? -1 : 1
    var speed = direction * Double(motion.int64(in: 25...60))
    sim.momentum.isTracking = true
    for _ in 0..<ScenarioSimulation.touchFrames { frame(scroll: CGFloat(speed)) }
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    let touchAt = motion.int64(in: 0...2) == 0 ? Int(motion.int64(in: 10...40)) : nil
    let releasesBefore = source.changes.holdLog.releases.count
    var coastFrames = 0
    while abs(speed) >= ScenarioSimulation.stopSpeed {
      if let touchAt, coastFrames >= touchAt { break }
      speed *= ScenarioSimulation.decay
      frame(scroll: CGFloat(speed.rounded())) { if coastFrames == 0 { resolvers.releaseParked() } }
      coastFrames += 1
    }
    let held = source.changes.held.flatMap(\.work.ids)
    let heldGrowth = source.changes.held.compactMap(\.work.growth)
    let heldMedia = heldGrowth.filter(changesMedia)
    tally.momentums += 1
    if touchAt != nil {
      sim.momentum.isTracking = true
    } else {
      sim.momentum.isDecelerating = false
    }
    frame()
    checkRelease(
      held: held, growth: heldGrowth, media: heldMedia, releasesBefore: releasesBefore,
      reason: touchAt == nil ? .stopped : .touch)
    // Until a link card's and a media box's growth were held, the next such job waits for the next fling (this one's
    // row may have been off the band).
    resolvers.parksGrowth = tally.growthsHeld == tally.mediaGrowthsHeld || tally.mediaGrowthsHeld == 0
    sim.momentum.isDecelerating = false
    sim.momentum.isTracking = false
    frames(4)
  }

  /// The pill's tap: every waiting late change applies now (a user action), and "N new" is acknowledged.
  private func tapPill() {
    sim.begin("pill", moving: false)
    if removesAnchorAtPill, tally.pillTaps == 0 { removeAnchoredRows() }
    guard source.waitingLateCount > 0 || source.newPostsCount > 0 else {
      frames(10)
      return
    }
    tally.pillTaps += 1
    tally.lateWaited += source.waitingLateCount
    frame(userAction: true) {
      source.showWaitingChanges()
      source.acknowledgeNewPosts()
    }
    frames(10)
  }

  // MARK: Checks

  /// Every top insert and every growth held during the momentum applied in the frame that ended it, in one batch, with
  /// one release: the inserts inserted, the growths declared.
  private func checkRelease(
    held: [EventID], growth: [EventID], media: [EventID], releasesBefore: Int, reason: GrowthHoldRelease
  ) {
    let log = source.changes.holdLog
    let releases = Array(log.releases.dropFirst(releasesBefore))
    guard !held.isEmpty || !growth.isEmpty else { return }
    tally.heldTop += held.count
    tally.growthsHeld += growth.count
    tally.mediaGrowthsHeld += media.count
    let expected = Set(held.filter { source.post(HomeTimelineSource.rowID($0)) != nil }.map(HomeTimelineSource.rowID))
    let inserted = Set(sim.frameBatches.flatMap(\.insertedIDs))
    let grown = Set(growth.map(HomeTimelineSource.rowID).filter { source.index(of: $0) != nil })
    let declared = Set(sim.frameBatches.flatMap(\.heightChanges.keys))
    let problems = [
      releases.count == 1 ? nil : "\(releases.count) releases",
      releases.first?.reason == reason ? nil : "reason \(releases.first?.reason.rawValue ?? "none")",
      log.releasedWhileDecelerating == 0 ? nil : "\(log.releasedWhileDecelerating) released while decelerating",
      source.changes.heldCount == 0 ? nil : "\(source.changes.heldCount) still held",
      sim.frameBatches.count == 1 ? nil : "\(sim.frameBatches.count) batches in the release frame",
      expected.isSubset(of: inserted) ? nil : "\(expected.subtracting(inserted).count) held posts not inserted",
      grown.isSubset(of: declared) ? nil : "\(grown.subtracting(declared).count) held growths not declared",
    ].compactMap { $0 }
    if !problems.isEmpty { sim.record(.releaseNotOneBatch, problems.joined(separator: "; ")) }
  }
}

// MARK: Growth

extension HomeWorkloadSimulation {
  /// Whether post `id`'s held growth is its media box's: the media layout its row shows differs from its post's now.
  func changesMedia(_ id: EventID) -> Bool {
    guard let shown = source.post(HomeTimelineSource.rowID(id)), let post = source.materializer.post(id) else {
      return false
    }
    return HomeTimelineSource.layout(of: shown).media != HomeTimelineSource.layout(of: post).media
  }

  /// The jobs the resolvers park for a fling's coast (`WorkloadResolvers.parksGrowth`): a link page until a link card's
  /// growth was held (unless pages name nothing), and a single picture without `imeta dim` on a shown row, whose
  /// picture changes its box's height, until a media box's was.
  func parks(_ job: ResolveJob) -> Bool {
    switch job {
    case .preview:
      return !resolvers.pagesNameNothing && tally.growthsHeld == tally.mediaGrowthsHeld
    case .image(let url, .media):
      guard tally.mediaGrowthsHeld == 0 else { return false }
      let size = WorkloadResolvers.picture(for: url)
      let aspect = PictureSize(width: size.pixelWidth, height: size.pixelHeight).map(HomeMediaLayout.picture)
      guard let aspect, aspect > HomeMediaLayout.capAspect else { return false }
      return source.rowIDs.contains { id in
        guard let post = source.post(id) else { return false }
        return post.learningMediaURL == url && post.resolved.mediaSize == nil
      }
    default:
      return false
    }
  }
}

// MARK: Containers

extension HomeWorkloadSimulation {
  /// A post's row: not the row that closes the window, nor a gap row.
  static func isPostRow(_ id: TimelineRowID) -> Bool {
    id != HomeTimelineSource.gapRowID && HomeGap.lowerBound(of: id) == nil
  }

  func frames(_ count: Int) {
    for _ in 0..<count { frame() }
  }

  fileprivate func count(_ batch: TimelineApplyBatch) {
    let late = batch.insertedIDs.filter { source.lateInsertedIDs.contains($0) }.count
    tally.late += late
    tally.removed += batch.removedIDs.count
    tally.resolved += batch.updatedIDs.count
    let grown = batch.heightChanges.keys.filter(Self.isPostRow)
    let media = mediaKeys.changed(in: batch) { source.post($0) }
    tally.growths += grown.count
    tally.mediaGrowths += media.count
    if let anchor = source.readingAnchor?.rowID, let anchorIndex = batch.rowIDs.firstIndex(of: anchor) {
      let above = grown.filter { batch.rowIDs.firstIndex(of: $0).map { $0 < anchorIndex } == true }
      tally.growthsAboveAnchor += above.count
      tally.mediaGrowthsAboveAnchor += above.filter(media.contains).count
    }
    // Appended: below every row the batch kept (not the gap row); the first batch fills an empty list.
    let inserted = Set(batch.insertedIDs)
    let below = batch.rowIDs.lastIndex { !inserted.contains($0) }.map { batch.rowIDs[($0 + 1)...] } ?? []
    let appended = batch.rowIDs.count == batch.insertedIDs.count ? 0 : below.filter(Self.isPostRow).count
    let filled = batch.filledGap == nil ? 0 : batch.insertedIDs.filter(Self.isPostRow).count
    tally.appended += appended
    tally.filled += filled
    tally.top += batch.insertedIDs.filter(Self.isPostRow).count - late - appended - filled
  }

  /// The line the test prints per seed (compared between runs like the synthetic workload's lines).
  var summary: String {
    let deviation = max(retiredDeviation, sim.maxDeviation.values.max() ?? 0)
    return
      "home workload seed \(seed): \(tally), \(resolvers.tally), max deviation \(ContainerSimulation.format(deviation)) pt, "
      + "violations \(violations.count)"
  }

  /// The checks the home source needs, and the tally's observer.
  fileprivate func configure() {
    let home = source
    sim.isLateInsert = { [unowned home] in home.lateInsertedIDs.contains($0) }
    sim.isLateRemoval = { _ in true }
    sim.judgesLateInsertsByPosition = true
    sim.isAskedChange = { [weak self] batch, id in self?.isGapLoadChange(batch, id) ?? false }
    sim.checkAsAWorkload()
    home.addApplyObserver { [weak self] batch in self?.count(batch) }
    resolvers.growsRow = { [weak self] job in self?.parks(job) ?? false }
    home.gapLoadRequested = { [weak self] id, range in self?.startGapLoad(id, range) }
    home.gapsOnScreenChanged = { [weak self] ranges in self?.world.gapsOnScreen(ranges) }
    shownGaps = []
    attachResolvers()
  }

  /// Relaunch (the relaunch exercise): a new source given the first page `first` read from the same store, with its
  /// restore, shown in a new container built before the source's first tick; what the container before recorded is
  /// kept.
  func relaunch(_ first: (page: HomeStorePage, restore: HomeRestore?)) {
    retiredViolations += sim.violations
    retiredDeviation = max(retiredDeviation, sim.maxDeviation.values.max() ?? 0)
    retiredAnchorRemovals += sim.anchorRemovals
    sim.tearDown()
    let home = HomeTimelineSource(
      authors: Set(HomeWorld.follows), diagnosticsName: "home-\(seed)-relaunch", mutant: homeMutant)
    home.showGaps(world.gaps)
    home.start(first.page.events, context: first.page.context, cut: first.page.cut)
    if let restore = first.restore { home.restore(restore) }
    source = home
    // The list appears before the source's first frame, as it usually does in the app: the first page and the restore
    // reach it as a batch.
    sim = ContainerSimulation(home: home, seed: seed, mutant: mutant, listFirst: true)
    configure()
  }
}
