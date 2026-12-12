import AstrenzaCore
import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import ResolverCore
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// A profile list's workload (decision 0002, "Profiles"; TL-1): the real container shows a profile source
/// (`HomeTimelineSource(profile:)`) frame by frame while a seeded reader reads, drags, flings, taps "more" and "less",
/// the pill and the end row. A seeded feed brings what a profile gets in the app: newer posts (late inserts below the
/// header), deletions, a newer kind 0 with a long bio and a kind 3 (header resolves), and the older pages the end row's
/// taps ask for, some of which fail. The workload's resolvers (`WorkloadResolvers`, the real scheduler) look up the
/// author's kind 0 and bring the badge verdict, the banner, the avatar, the emoji and the link previews. Every frame
/// is checked like the home workload: the anchored post within 1 pt, no height or structure change while the list
/// decelerates except a page appended above the end row, R11 for late inserts and removals, no height change a batch
/// did not declare (the header's only declared one is the bio's), and no resolver job started while the list moves.
///
/// The reader's motion and the feed are drawn from their own generators, derived from the seed.
@MainActor
final class ProfileWorkloadSimulation {
  static let signer = HomeWorldPlan.authors[0]
  static var author: PublicKey { signer.publicKey }
  /// Frames of the run, before the settling ones.
  static let duration = 4_000
  static let firstPage = 30
  static let pageSize = 20
  static let pages = 4
  /// The feed's kind 0 is this far newer than the resolvers' lookup, so the lookup's (no bio) never replaces it.
  static let profileLead: Int64 = 3_600

  let seed: UInt64
  let source: HomeTimelineSource
  let sim: ContainerSimulation
  let resolvers: WorkloadResolvers
  var motion: SeededRandom
  private var feed: SeededRandom
  /// Virtual milliseconds of the world (`HomeWorkloadSimulation.worldStep` per frame).
  private var now: Int64 = 0
  /// The newest post's and the oldest given post's times.
  private var newest: Int64
  private var oldest: Int64
  /// Events the resolvers stored, received in the next frame as the store's batch would be.
  private var stored: [Event] = []
  /// The end row's tap asked for a page: the frame it ends in.
  var pageDue: Int?
  var pagesAsked = 0
  /// The posts of the pages the end row's taps brought.
  private var pagePosts: Set<TimelineRowID> = []
  private var movedLastFrame = false
  /// The feed stops for the settling frames, so what waits at the end is what the run left.
  private var feeding = true
  var tally = Tally()

  struct Tally: CustomStringConvertible {
    var frames = 0
    var late = 0
    var removed = 0
    var resolved = 0
    var headerResolves = 0
    var pages = 0
    var appended = 0
    var failedPages = 0
    var bioOpens = 0
    var bioCloses = 0
    /// Bio changes that applied while the header was not the anchor (the header grew or shrank above it).
    var bioAboveAnchor = 0
    var momentums = 0
    var pillTaps = 0
    var waitingFrames = 0
    var endTaps = 0

    var description: String {
      "frames \(frames) late \(late) removed \(removed) resolved \(resolved) header resolves \(headerResolves) "
        + "pages \(pages) (posts \(appended), failed \(failedPages)) bio opens \(bioOpens) closes \(bioCloses) "
        + "(above the anchor \(bioAboveAnchor)) momentums \(momentums) pill taps \(pillTaps) "
        + "waiting frames \(waitingFrames) end taps \(endTaps)"
    }
  }

  init(seed: UInt64, mutant: CollectionTimelineMutant? = nil, profileMutant: HomeTimelineMutant? = nil) {
    self.seed = seed
    motion = SeededRandom(seed: seed).fork(0x9F_0F11)
    var feed = SeededRandom(seed: seed).fork(0x9F_0F12)
    resolvers = WorkloadResolvers(seed: seed)
    newest = World.epoch
    var oldest = World.epoch
    var page: [Event] = []
    for _ in 0..<Self.firstPage {
      oldest -= feed.int64(in: 30...600)
      page.append(Self.post(at: oldest, seed: seed, shape: feed.int64(in: 0...5)))
    }
    (self.feed, self.oldest) = (feed, oldest)
    let source = HomeTimelineSource(
      profile: ProfileHeader(author: Self.author), tab: .replies, mutant: profileMutant)
    self.source = source
    source.start(page, cut: false)
    sim = ContainerSimulation(home: source, seed: seed, mutant: mutant)
    configure()
  }

  func tearDown() {
    sim.tearDown()
    let display = ResolverDisplay.shared
    display.images = nil
    display.mobileData = false
  }

  var violations: [SimulationViolation] { sim.violations }

  /// The line the test prints per seed (compared between runs like the home workload's lines).
  var summary: String {
    "profile workload seed \(seed): \(tally), \(resolvers.tally), max deviation "
      + "\(ContainerSimulation.format(sim.maxDeviation.values.max() ?? 0)) pt, violations \(violations.count)"
  }

  // MARK: Run

  func run() {
    sim.begin("start", moving: false)
    frames(20)
    source.setEnd(.more)
    // Two seeded motions, then the next exercise in turn, so every run has each of them whatever the seed draws.
    var turn = 0
    while tally.frames < Self.duration {
      if turn % 3 == 2 {
        switch turn / 3 % 4 {
        case 0: tapBio()
        case 1: tapEnd()
        case 2: tapPill()
        default: toTop()
        }
      } else {
        switch motion.int64(in: 0...7) {
        case 0...2: read()
        case 3...4: drag()
        default: fling()
        }
      }
      turn += 1
    }
    feeding = false
    sim.begin("settle", moving: false)
    frames(60)
    frame(userAction: true) { source.showWaitingChanges() }
    frames(10)
    // Every post the materializer kept is shown, in its order, between the header and the end row.
    let shown = source.rowIDs.filter { $0 != ProfileListState.headerRowID && $0 != HomeTimelineSource.gapRowID }
    let accepted = source.materializer.order.map { HomeTimelineSource.rowID($0.id) }
    if shown != accepted || source.rowIDs.first != ProfileListState.headerRowID
      || source.rowIDs.last != HomeTimelineSource.gapRowID
    {
      sim.record(.workloadMissing, "\(accepted.count) accepted posts, \(shown.count) shown, or the frame rows moved")
    }
  }

  /// One frame: the resolvers' due jobs end, the feed's events and the stored profiles reach the source, then the
  /// container's frame.
  func frame(scroll: CGFloat = 0, userAction: Bool = false, before: () -> Void = {}) {
    tally.frames += 1
    if source.waitingLateCount > 0 { tally.waitingFrames += 1 }
    resolvers.listMoves = movedLastFrame && listMoves
    let startedWhileMoving = resolvers.tally.startedWhileMoving
    let headerWasAnchor = sim.pinnedRow == ProfileListState.headerRowID
    sim.step(scroll: clamped(scroll), userAction: userAction) {
      now += HomeWorkloadSimulation.worldStep
      let results = resolvers.answer(until: now) { stored.append($0) }
      if !results.isEmpty { source.receive(resolved: results) }
      var events = stored
      stored = []
      if feeding {
        events += feedEvents()
        answerPage()
      }
      if !events.isEmpty { source.receive(events) }
      before()
    }
    movedLastFrame = listMoves
    let added = resolvers.tally.startedWhileMoving - startedWhileMoving
    if added > 0 { sim.record(.resolvedWhileMoving, "\(added) resolver jobs started while the list moved") }
    if sim.frameBatches.contains(where: { $0.heightChanges.keys.contains(ProfileListState.headerRowID) }),
      !headerWasAnchor
    {
      tally.bioAboveAnchor += 1
    }
  }

  func frames(_ count: Int) {
    for _ in 0..<count { frame() }
  }

  var listMoves: Bool { sim.momentum.isTracking || sim.momentum.isDecelerating }

  /// The user's motion kept inside the content (no bounce: the simulation has none).
  func clamped(_ delta: CGFloat) -> CGFloat {
    let view = sim.collectionView
    let top = -view.adjustedContentInset.top
    let bottom = max(top, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
    let target = min(max(view.contentOffset.y + delta, top), bottom)
    return (target - view.contentOffset.y).rounded()
  }

}

// MARK: Feed

extension ProfileWorkloadSimulation {

  private func nextOlderPost() -> Event {
    oldest -= feed.int64(in: 30...600)
    return post(at: oldest)
  }

  private func post(at time: Int64) -> Event {
    Self.post(at: time, seed: seed, shape: feed.int64(in: 0...5))
  }

  /// A post of a seeded shape: short, long, with a media box (with or without `dim`), with a link, with an emoji.
  private static func post(at time: Int64, seed: UInt64, shape: Int64) -> Event {
    let label = "\(seed)-\(time)"
    switch shape {
    case 0: return HomeFixtures.event(Self.author, time, content: "short \(label)")
    case 1:
      return HomeFixtures.event(
        Self.author, time, content: String(repeating: "a longer post that wraps \(label) ", count: 6))
    case 2:
      let url = "https://media.example.com/\(label).jpg"
      return HomeFixtures.event(
        Self.author, time, tags: [["imeta", "url \(url)", "dim 1200x900"]], content: "picture \(url)")
    case 3: return HomeFixtures.event(Self.author, time, content: "picture https://media.example.com/\(label).png")
    case 4: return HomeFixtures.event(Self.author, time, content: "read https://example.com/page/\(label)")
    default:
      return HomeFixtures.event(
        Self.author, time, tags: [["emoji", "wave", WorkloadResolvers.wave]], content: "with :wave: \(label)")
    }
  }

  /// What the store inserts for the profile this frame: a newer post, a deletion of a shown post, a newer kind 0 with
  /// a long bio, a kind 3.
  private func feedEvents() -> [Event] {
    let seconds = World.epoch + now / 1000
    var events: [Event] = []
    if feed.int64(in: 0...79) == 0 {
      newest = max(newest + 1, seconds)
      events.append(post(at: newest))
    }
    if feed.int64(in: 0...299) == 0, let target = visiblePost() {
      events.append(HomeFixtures.deletion(Self.author, seconds + 1, of: [target]))
    }
    // A long bio early in every run (the bio's exercises need one), then now and then a newer one of any length.
    if tally.frames == 60 || feed.int64(in: 0...249) == 0 {
      let lines = (0..<(tally.frames == 60 ? 9 : Int(feed.int64(in: 1...9)))).map { "bio line \($0) at \(now) :wave:" }
      let content = """
        {"name":"profile \(now) :wave:","about":"\(lines.joined(separator: "\\n"))",\
        "picture":"https://avatars.example.com/profile.png","banner":"https://avatars.example.com/banner.png",\
        "nip05":"author@example.com"}
        """
      events.append(
        HomeFixtures.event(
          Self.author, seconds + Self.profileLead, kind: 0, tags: [["emoji", "wave", WorkloadResolvers.wave]],
          content: content))
    }
    if feed.int64(in: 0...399) == 0 {
      let count = Int(feed.int64(in: 1...300))
      events.append(
        HomeFixtures.event(
          Self.author, seconds + 3, kind: 3, tags: (0..<count).map { ["p", HomeFixtures.key($0).hex] }))
    }
    return events
  }

  private func visiblePost() -> EventID? {
    let posts = sim.visibleRows().compactMap { source.post($0.rowID)?.id }
    guard !posts.isEmpty else { return nil }
    return posts[Int(feed.int64(in: 0...Int64(posts.count - 1)))]
  }

  /// A page the end row asked for ends: the second one fails once, the others bring older posts until the author has
  /// none.
  private func answerPage() {
    guard let due = pageDue, tally.frames >= due else { return }
    pageDue = nil
    if pagesAsked == 2, tally.failedPages == 0 {
      tally.failedPages += 1
      source.setEnd(.failed("No relay answered"))
      return
    }
    guard tally.pages < Self.pages else {
      source.setEnd(.exhausted)
      return
    }
    tally.pages += 1
    let page = (0..<Self.pageSize).map { _ in nextOlderPost() }
    tally.appended += page.count
    pagePosts.formUnion(page.map { HomeTimelineSource.rowID($0.id) })
    source.receive(page)
    source.setEnd(.more)
  }

  /// The checks the profile source needs, and the tally's observer.
  private func configure() {
    let source = source
    sim.isLateInsert = { [unowned source] in source.lateInsertedIDs.contains($0) }
    sim.isLateRemoval = { _ in true }
    sim.judgesLateInsertsByPosition = true
    // A page lands between the last post and the end row, a change the user asked for with the end row's tap.
    sim.isAskedChange = { [weak self] batch, id in
      batch.filledGaps.contains(HomeTimelineSource.gapRowID) && self?.pagePosts.contains(id) == true
    }
    sim.allowsAppendsWhileDecelerating = true
    sim.checksUndeclaredHeightChanges = true
    source.addApplyObserver { [weak self] batch in self?.count(batch) }
    // The end row's tap reaches the profile's model in the app; here the page ends after a seeded number of frames.
    source.profile?.actions = { [weak self] action in
      guard let self, action == .loadOlder else { return }
      source.setEnd(.loading)
      pageDue = tally.frames + Int(motion.int64(in: 10...60))
    }
    let display = ResolverDisplay.shared
    display.mobileData = false
    source.setMobileData(false)
    source.resolverFeed = resolvers
    source.pictureReady = { [images = resolvers.images] in images.image($0, $1) != nil }
    display.images = resolvers.images
  }

  private func count(_ batch: TimelineApplyBatch) {
    tally.late += batch.insertedIDs.filter { source.lateInsertedIDs.contains($0) }.count
    tally.removed += batch.removedIDs.count
    tally.resolved += batch.updatedIDs.count
    if batch.updatedIDs.contains(ProfileListState.headerRowID) { tally.headerResolves += 1 }
  }
}
