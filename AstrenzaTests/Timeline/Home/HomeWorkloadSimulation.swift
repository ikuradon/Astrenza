import AstrenzaCore
import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The real-data timeline workload (decision 0002, M2b-6b; TL-1 on real data): the world loop (fake relays, sessions,
/// the home sync machine, a recording in-memory store) runs a seeded `HomeWorldPlan` in virtual time; what the store
/// inserts feeds the home source (`HomeTimelineSource`, through the materializer) frame by frame; the real container
/// shows it in the frame-stepped simulation while a seeded reader reads, drags, flings and taps the pill. Every frame
/// is checked like the synthetic workload (the anchored post within 1 pt, no height or structure change while the list
/// decelerates except an append below the last row, R11 for late inserts and removals), and also for height changes
/// no batch announced. Each momentum's held top inserts must apply in one batch when it ends.
///
/// The reader's motion is drawn from its own generator, derived from the seed (the plan has another), so neither
/// changes the other.
@MainActor
final class HomeWorkloadSimulation {
  /// Virtual milliseconds of the world per display frame.
  static let worldStep: Int64 = 50

  let seed: UInt64
  private(set) var world: HomeWorld
  let source: HomeTimelineSource
  let sim: ContainerSimulation
  private var motion: SeededRandom
  private var worldTime: Int64 = 0
  /// Frames the reader waits at the start, before the newest removal exercise (timing differs between devices; a test
  /// varies it).
  private let warmUpFrames: Int
  /// What applied on screen, for the coverage checks and the summary line.
  private(set) var tally = Tally()

  struct Tally: CustomStringConvertible {
    var frames = 0
    var top = 0
    var late = 0
    var removed = 0
    var resolved = 0
    var appended = 0
    var heldTop = 0
    var momentums = 0
    var lateWaited = 0
    var pillTaps = 0
    /// Frames in which a late change waited under R11.
    var waitingFrames = 0
    var deletionExercises = 0
    var newestRemovalExercises = 0

    var description: String {
      "frames \(frames) top \(top) late \(late) removed \(removed) resolved \(resolved) appended \(appended) "
        + "held top \(heldTop) in \(momentums) momentums, late waited \(lateWaited) (\(waitingFrames) frames), pill taps \(pillTaps), "
        + "deletion exercises \(deletionExercises), newest removal exercises \(newestRemovalExercises)"
    }
  }

  init(
    seed: UInt64, mutant: CollectionTimelineMutant? = nil, homeMutant: HomeTimelineMutant? = nil,
    warmUpFrames: Int = 30
  ) throws {
    self.seed = seed
    self.warmUpFrames = warmUpFrames
    motion = SeededRandom(seed: seed).fork(0x6B_0D0F)
    world = HomeWorld(plan: HomeWorldPlan(seed: seed))
    let home = HomeTimelineSource(
      authors: Set(HomeWorld.follows), diagnosticsName: "home-\(seed)", mutant: homeMutant)
    let first = try HomeStoreReads.firstPage(world.store, authors: HomeWorld.follows)
    home.start(first.events, context: first.context, cut: first.cut)
    source = home
    world.start()
    sim = ContainerSimulation(home: home, seed: seed, mutant: mutant)
    sim.isLateInsert = { [unowned home] in home.lateInsertedIDs.contains($0) }
    sim.isLateRemoval = { _ in true }
    sim.judgesLateInsertsByPosition = true
    sim.allowsAppendsWhileDecelerating = true
    sim.checksUndeclaredHeightChanges = true
    home.addApplyObserver { [weak self] batch in self?.count(batch) }
  }

  func tearDown() { sim.tearDown() }

  var violations: [SimulationViolation] { sim.violations + worldViolations }
  private var worldViolations: [SimulationViolation] = []

  // MARK: Run

  /// Reads until the plan's time is over, then settles.
  func run() throws {
    sim.begin("start", moving: false)
    frames(warmUpFrames)
    newestRemovalExercise()
    while worldTime < HomeWorldPlan.duration {
      // One pill tap per seed at least, past the middle of the plan, once something waits or is new.
      if tally.pillTaps == 0, worldTime > HomeWorldPlan.duration / 2,
        source.waitingLateCount > 0 || source.newPostsCount > 0
      {
        tapPill()
        continue
      }
      switch motion.int64(in: 0...9) {
      case 0...2: read()
      case 3...5: drag()
      case 6...8: fling()
      default: tapPill()
      }
    }
    sim.begin("settle", moving: false)
    frames(60)
    // The waiting changes apply (a user action), then no row shows a post a stored deletion removed.
    frame(userAction: true) { source.showWaitingChanges() }
    frames(10)
    let deleted = source.rowIDs.filter { $0 != HomeTimelineSource.gapRowID && source.post($0) == nil }
    if !deleted.isEmpty {
      sim.record(.workloadMissing, "\(deleted.count) deleted posts still shown")
    }
    // Every post the materializer accepted and kept is shown, in its order: no live post was removed or lost.
    let shown = source.rowIDs.filter { $0 != HomeTimelineSource.gapRowID }
    let accepted = source.materializer.order.map { HomeTimelineSource.rowID($0.id) }
    if shown != accepted {
      sim.record(
        .workloadMissing,
        "\(accepted.count) accepted posts, \(shown.count) shown, \(Set(accepted).subtracting(shown).count) missing")
    }
    for problem in world.violations {
      worldViolations.append(
        SimulationViolation(frame: sim.frame, phase: "world", kind: .workloadMissing, detail: problem))
    }
  }

  /// One frame: the world runs one step and the source receives what the store inserted, then the container's frame.
  private func frame(scroll: CGFloat = 0, userAction: Bool = false, before: () -> Void = {}) {
    tally.frames += 1
    if source.waitingLateCount > 0 { tally.waitingFrames += 1 }
    sim.step(scroll: clamped(scroll), userAction: userAction) {
      worldTime += Self.worldStep
      let events = world.advance(to: worldTime)
      if !events.isEmpty,
        let context = try? HomeStoreReads.context(
          for: events, in: world.store, hasProfile: { source.materializer.profile($0) != nil })
      {
        source.receive(events, context: context)
      }
      before()
    }
  }

  private func frames(_ count: Int) {
    for _ in 0..<count { frame() }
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
      frame(scroll: CGFloat(speed.rounded()))
      coastFrames += 1
    }
    let held = source.changes.held.flatMap(\.work.ids)
    tally.momentums += 1
    if touchAt != nil {
      sim.momentum.isTracking = true
    } else {
      sim.momentum.isDecelerating = false
    }
    frame()
    checkRelease(held: held, releasesBefore: releasesBefore, reason: touchAt == nil ? .stopped : .touch)
    sim.momentum.isDecelerating = false
    sim.momentum.isTracking = false
    frames(4)
  }

  /// The pill's tap: every waiting late change applies now (a user action), and "N new" is acknowledged.
  private func tapPill() {
    sim.begin("pill", moving: false)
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

  /// Every top insert held during the momentum applied in the frame that ended it, in one batch, with one release.
  private func checkRelease(held: [EventID], releasesBefore: Int, reason: GrowthHoldRelease) {
    let log = source.changes.holdLog
    let releases = Array(log.releases.dropFirst(releasesBefore))
    guard !held.isEmpty else { return }
    tally.heldTop += held.count
    let expected = Set(held.filter { source.post(HomeTimelineSource.rowID($0)) != nil }.map(HomeTimelineSource.rowID))
    let inserted = Set(sim.frameBatches.flatMap(\.insertedIDs))
    let problems = [
      releases.count == 1 ? nil : "\(releases.count) releases",
      releases.first?.reason == reason ? nil : "reason \(releases.first?.reason.rawValue ?? "none")",
      log.releasedWhileDecelerating == 0 ? nil : "\(log.releasedWhileDecelerating) released while decelerating",
      source.changes.heldCount == 0 ? nil : "\(source.changes.heldCount) still held",
      sim.frameBatches.count == 1 ? nil : "\(sim.frameBatches.count) batches in the release frame",
      expected.isSubset(of: inserted) ? nil : "\(expected.subtracting(inserted).count) held posts not inserted",
    ].compactMap { $0 }
    if !problems.isEmpty { sim.record(.releaseNotOneBatch, problems.joined(separator: "; ")) }
  }

  private func count(_ batch: TimelineApplyBatch) {
    let late = batch.insertedIDs.filter { source.lateInsertedIDs.contains($0) }.count
    tally.late += late
    tally.removed += batch.removedIDs.count
    tally.resolved += batch.updatedIDs.count
    // Appended: below every row the batch kept (not the gap row); the first batch fills an empty list.
    let inserted = Set(batch.insertedIDs)
    let below = batch.rowIDs.lastIndex { !inserted.contains($0) }.map { batch.rowIDs[($0 + 1)...] } ?? []
    let appended =
      batch.rowIDs.count == batch.insertedIDs.count ? 0 : below.filter { $0 != HomeTimelineSource.gapRowID }.count
    tally.appended += appended
    tally.top += batch.insertedIDs.filter { $0 != HomeTimelineSource.gapRowID }.count - late - appended
  }

  /// The line the test prints per seed (compared between runs like the synthetic workload's lines).
  var summary: String {
    let deviation = sim.maxDeviation.values.max() ?? 0
    return "home workload seed \(seed): \(tally), max deviation \(ContainerSimulation.format(deviation)) pt, "
      + "violations \(violations.count)"
  }
}

// MARK: The newest removal exercise

extension HomeWorkloadSimulation {
  /// The reader scrolls to the top; the newest post's author deletes it (the removal waits on screen under R11), then
  /// a post lands between it and the next post: it waits under R11 too, since the removed row is still shown.
  ///
  /// The exercise needs the two newest shown posts to be the two newest accepted posts (none waits between them), at
  /// least 2 s apart (room for the post between), the newest by a home author and on screen. Which posts are there depends on the
  /// frames the reader took so far, so on the row layout of the device (its screen and OS version): when they are not,
  /// a home author first posts a note 2 s newer than every accepted post; it applies as a top insert, and the reader
  /// scrolls to the top again. Both changes must wait on screen, else the run records a violation.
  private func newestRemovalExercise() {
    var newest = newestTwo()
    for _ in 0..<5 where newest == nil { newest = postNewest() }
    guard let shown = newest, let signer = HomeWorld.signer(of: shown[0].author) else { return }
    let now = World.epoch + worldTime / 1000
    world.publish(signer.sign(createdAt: now + 1, kind: 5, tags: [["e", shown[0].id.hex]], content: "exercise"))
    for _ in 0..<60 where !source.materializer.isRemoved(shown[0].id) { frame() }
    let removal = HomeLateChange.remove(HomeTimelineSource.rowID(shown[0].id))
    let removalWaits = source.changes.waitingLate.contains { $0.change == removal }
    let between = signer.sign(
      createdAt: shown[1].order.createdAt + 1, kind: 1, content: "exercise between \(shown[1].order.createdAt)")
    world.storeLate(between)
    frames(20)
    let betweenWaits = source.changes.waitingLate.contains {
      if case .insert(between.id, _) = $0.change { return true }
      return false
    }
    // The exercise proves something only when both changes wait on screen.
    guard removalWaits, betweenWaits else {
      sim.record(
        .workloadMissing,
        "newest removal exercise: removal waited \(removalWaits), post between waited \(betweenWaits)")
      return
    }
    tally.newestRemovalExercises += 1
  }

  /// Scrolls to the top, then returns the two newest shown posts when they are the two newest accepted posts, at least
  /// 2 s apart, the newest one's author is a home author, and the newest one is on screen (a top insert that applied
  /// after the scroll sits above the viewport, where its removal would not wait).
  private func newestTwo() -> [HomePost]? {
    sim.begin("to top", moving: true)
    sim.momentum.isTracking = true
    for _ in 0..<60 where sim.collectionView.contentOffset.y > -sim.collectionView.adjustedContentInset.top {
      frame(scroll: -400)
    }
    sim.momentum.isTracking = false
    sim.begin("newest removal", moving: false)
    frames(4)
    let shown = source.rowIDs.prefix(2).compactMap { source.post($0) }
    guard shown.count == 2, source.materializer.order.prefix(2).elementsEqual(shown.map(\.order)),
      shown[0].order.createdAt - shown[1].order.createdAt >= 2,
      HomeWorld.signer(of: shown[0].author) != nil,
      sim.visibleRows().contains(where: { $0.rowID == HomeTimelineSource.rowID(shown[0].id) })
    else { return nil }
    return shown
  }

  /// A home author (on the relay reachable from the start) posts a note 2 s newer than every accepted post; once it
  /// applied on top, the reader scrolls to the top again.
  private func postNewest() -> [HomePost]? {
    sim.begin("newest post", moving: false)
    let now = World.epoch + worldTime / 1000
    let createdAt = max(now + 1, (source.materializer.order.first?.createdAt ?? now) + 2)
    let note = HomeWorldPlan.authors[0].sign(createdAt: createdAt, kind: 1, content: "exercise newest \(createdAt)")
    world.publish(note)
    let row = HomeTimelineSource.rowID(note.id)
    for _ in 0..<60 where source.index(of: row) == nil { frame() }
    return newestTwo()
  }
}
