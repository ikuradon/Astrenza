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

/// A profile list's workload (decision 0002, "Profiles"; TL-1): the real container shows a profile source
/// (`HomeTimelineSource(profile:)`) frame by frame while a seeded reader reads, drags, flings, taps "more" and "less",
/// the pill and the end row. A seeded feed brings what a profile gets in the app: newer posts (late inserts below the
/// header), deletions, a newer kind 0 with a long bio and a kind 3 (header resolves), and the older pages the end row's
/// taps ask for, some of which fail. The workload's resolvers (`WorkloadResolvers`, the real scheduler) look up the
/// author's kind 0 and bring the badge verdict, the banner, the avatar, the emoji and the link previews. Every frame
/// is checked like the home workload: the anchored post within 1 pt, no height or structure change while the list
/// decelerates except a page appended above the end row, R11 for late inserts and removals, no height change a batch
/// did not declare (the header's only declared one is the bio's), and no resolver job started while the list moves.
/// Mobile data mode (R7) is on for a third of the run, the first in odd seeds and the middle one in even ones, with a
/// tap on the header avatar's load button while the header shows it.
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
  var feed: SeededRandom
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
  var pagePosts: Set<TimelineRowID> = []
  private var movedLastFrame = false
  /// The media layouts the rows showed: which declared changes were a media box's.
  private var mediaKeys = WorkloadMediaKeys()
  /// The feed stops for the settling frames, so what waits at the end is what the run left.
  private var feeding = true
  var coverageState = ProfileWorkloadCoverage()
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
    /// "more" or "less" asked while the list decelerated.
    var bioDuringMomentum = 0
    /// Bio changes that applied while the header was not the anchor (the header grew or shrank above it).
    var bioAboveAnchor = 0
    var momentums = 0
    var pillTaps = 0
    /// Pill taps skipped at the container's limit (`removalsClampTheOffset()`).
    var pillSkips = 0
    var waitingFrames = 0
    var endTaps = 0
    var mobileDataFrames = 0
    var headerLoadTaps = 0
    var emptyOpens = 0
    var holes = 0
    var holesDuringMomentum = 0
    var gapRows = 0
    var gapTaps = 0
    var gapPosts = 0
    var gapFailures = 0
    /// Post rows whose height change a batch declared (a link card or a media box that resolved), and of those the
    /// media boxes' (a single picture without `imeta dim` that learned its size).
    var growths = 0
    var mediaGrowths = 0

    var description: String {
      "frames \(frames) late \(late) removed \(removed) resolved \(resolved) header resolves \(headerResolves) "
        + "pages \(pages) (posts \(appended), failed \(failedPages)) bio opens \(bioOpens) closes \(bioCloses) "
        + "(above the anchor \(bioAboveAnchor), during a momentum \(bioDuringMomentum)) momentums \(momentums) "
        + "pill taps \(pillTaps) (skipped \(pillSkips)) waiting frames \(waitingFrames) end taps \(endTaps) mobile data frames \(mobileDataFrames) "
        + "header load taps \(headerLoadTaps) empty opens \(emptyOpens) holes \(holes) (during a momentum "
        + "\(holesDuringMomentum)) gap rows \(gapRows) gap taps \(gapTaps) (posts \(gapPosts), failed \(gapFailures)) growths \(growths) "
        + "(media \(mediaGrowths))"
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
    // An even seed opens with nothing stored: the end row's load brings the first page (`openEmpty()`).
    source.start(seed % 2 == 0 ? [] : page, cut: false)
    sim = ContainerSimulation(home: source, seed: seed, mutant: mutant)
    configure()
    if seed % 2 == 0 {
      coverageState.firstPage = page
    } else {
      // A page cut at its limit claims from the second after its oldest post (`CoverageRecorder`); the newer half was
      // stored without a claim, so holes can open below what a later page claims (`cutHole()`).
      takeCoverage([(oldest + 1)...page[Self.firstPage / 2].createdAt])
    }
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
    openEmpty()
    // Two seeded motions, then the next exercise in turn, so every run has each of them whatever the seed draws.
    var turn = 0
    while tally.frames < Self.duration {
      if turn % 3 == 2 {
        exercise(turn / 3)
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
    // Not where the waiting removals leave the content too short for the offset (`tapPill()`): from the top.
    if removalsClampTheOffset() {
      toTop()
      sim.begin("settle", moving: false)
    }
    frame(userAction: true) { source.showWaitingChanges() }
    frames(10)
    checkRows()
  }

  /// The exercises, in turn.
  private func exercise(_ number: Int) {
    switch number % 8 {
    case 0: tapBio()
    case 1: holeWhileReading()
    case 2: tapEnd()
    case 3: holeDuringFling()
    case 4: tapPill()
    case 5: tapGap()
    case 6: bioDuringMomentum()
    default: toTop()
    }
  }

  /// One frame: the resolvers' due jobs end, the feed's events and the stored profiles reach the source, then the
  /// container's frame.
  func frame(scroll: CGFloat = 0, userAction: Bool = false, before: () -> Void = {}) {
    tally.frames += 1
    followMobileData()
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
        answerGapLoad()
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

  /// R7: on for the first third of the run in odd seeds, for the middle third in even ones.
  var mobileDataNow: Bool {
    let third = Self.duration / 3
    return seed % 2 == 1 ? tally.frames < third : tally.frames >= third && tally.frames < third * 2
  }

  /// Mobile data mode follows `mobileDataNow`; while it is on, the header avatar's load button is tapped once while the
  /// list is still and the header shows it (it loads the banner, the avatar and the emoji, as the button does).
  private func followMobileData() {
    let on = mobileDataNow
    let display = ResolverDisplay.shared
    if on != display.mobileData {
      display.mobileData = on
      source.setMobileData(on)
    }
    guard on else { return }
    tally.mobileDataFrames += 1
    guard tally.headerLoadTaps == 0, !listMoves, onScreen(ProfileListState.headerRowID),
      case .profileHeader(let row) = source.row(ProfileListState.headerRowID)?.content
    else { return }
    let waiting = row.header.waitingForTap(
      ready: { [images = resolvers.images] in images.image($0, $1) != nil }, loadable: HomeTimelineSource.isLoadable)
    guard !waiting.isEmpty else { return }
    tally.headerLoadTaps += 1
    for job in waiting { source.perform(.load(job)) }
  }

}

// MARK: Feed

extension ProfileWorkloadSimulation {

  private func nextOlderPost() -> Event {
    oldest -= feed.int64(in: 30...600)
    return post(at: oldest)
  }

  func post(at time: Int64) -> Event {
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
    // Not while the empty list's first load runs: what it brings is that load's.
    if feed.int64(in: 0...79) == 0, coverageState.firstPage.isEmpty, source.profile?.endFill == nil {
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
    coverOlder(down: oldest)
    source.setEnd(.more)
  }

  /// The checks the profile source needs, and the tally's observer.
  private func configure() {
    let source = source
    sim.isLateInsert = { [unowned source] in source.lateInsertedIDs.contains($0) }
    sim.isLateRemoval = { _ in true }
    sim.judgesLateInsertsByPosition = true
    // A page lands between the last post and the end row, a change the user asked for with the end row's tap.
    // A gap row's load is one the user asked for with its tap.
    sim.isAskedChange = { [weak self] batch, id in
      guard let self else { return false }
      return (batch.filledGaps.contains(HomeTimelineSource.gapRowID) && pagePosts.contains(id))
        || isGapLoadChange(batch, id)
    }
    source.gapLoadRequested = { [weak self] id, range in self?.startGapLoad(id, range) }
    sim.checkAsAWorkload()
    source.addApplyObserver { [weak self] batch in self?.count(batch) }
    // The end row's tap reaches the profile's model in the app; here the page ends after a seeded number of frames.
    source.profile?.actions = { [weak self] action in
      guard let self, action == .loadOlder else { return }
      source.setEnd(.loading)
      pageDue = tally.frames + Int(motion.int64(in: 10...60))
    }
    let display = ResolverDisplay.shared
    display.mobileData = mobileDataNow
    source.setMobileData(display.mobileData)
    source.resolverFeed = resolvers
    source.pictureReady = { [images = resolvers.images] in images.image($0, $1) != nil }
    display.images = resolvers.images
  }

  private func count(_ batch: TimelineApplyBatch) {
    tally.late += batch.insertedIDs.filter { source.lateInsertedIDs.contains($0) }.count
    tally.removed += batch.removedIDs.count
    tally.resolved += batch.updatedIDs.count
    if batch.updatedIDs.contains(ProfileListState.headerRowID) { tally.headerResolves += 1 }
    tally.gapRows += batch.insertedIDs.filter { HomeGap.lowerBound(of: $0) != nil }.count
    tally.growths += batch.heightChanges.keys.filter { source.post($0) != nil }.count
    tally.mediaGrowths += mediaKeys.changed(in: batch) { source.post($0) }.count
  }
}
