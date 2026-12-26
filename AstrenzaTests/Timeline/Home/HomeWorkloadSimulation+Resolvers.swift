import DebugTimelineWorld
import Foundation
import HomeTimeline
import ResolverCore
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The resolvers in the home workload (decision 0002, "Resolvers"): the source sends its rows' jobs and the list's
/// motion to scripted resolvers (`WorkloadResolvers`), whose profiles reach the store and whose pictures, verdicts and
/// previews reach the source while the list is read, dragged and flung. Every frame is checked like the rest of the
/// workload, so a result that changes a row's height is an undeclared height change, and a job that waits for the list's
/// rest and starts while it already moved in the frame before is a violation (decision 0002, "Scheduling"). Mobile data mode (R7) is on from the launch for the first
/// third of the plan in odd seeds, and for the middle third in even ones, with a tap on each kind of load button.
extension HomeWorkloadSimulation {
  /// The rows draw the workload's pictures, and a box's tap reaches its resolvers through the source, as in the app.
  func attachResolvers() {
    let resolvers = self.resolvers
    let display = ResolverDisplay.shared
    display.mobileData = mobileDataNow
    source.setMobileData(display.mobileData)
    source.resolverFeed = resolvers
    source.pictureReady = { [images = resolvers.images] in images.image($0, $1) != nil }
    display.images = resolvers.images
  }

  /// The app's display as it was before the workload.
  func detachResolvers() {
    let display = ResolverDisplay.shared
    display.images = nil
    display.mobileData = false
  }

  /// Inside a frame, before the world runs: the jobs due end, their profiles and notes in the store, the rest to the
  /// source.
  func answerResolvers() {
    let results = resolvers.answer(
      until: worldTime, store: { world.storeLate($0) }, stored: { (try? world.store.event(id: $0)) != nil })
    if !results.isEmpty { source.receive(resolved: results) }
  }

  /// Whether the list moves (a drag, a momentum).
  var listMoves: Bool { sim.momentum.isTracking || sim.momentum.isDecelerating }

  /// After a frame: starts while the list moved, of what waits for its rest, are a violation.
  func checkResolverStarts(before started: Int) {
    let added = resolvers.tally.startedWhileMoving - started
    if added > 0 { sim.record(.resolvedWhileMoving, "\(added) resolver jobs started while the list moved") }
  }

  /// R7: whether mobile data mode is on now. From the launch, the resolvers hear it before the first window and the
  /// rows on screen wait for a tap; turned on later, the rows on screen have mostly loaded already.
  var mobileDataNow: Bool {
    let third = HomeWorldPlan.duration / 3
    return seed % 2 == 1 ? worldTime < third : worldTime > third && worldTime < third * 2
  }

  /// How long before mobile data mode ends, from the launch, the list scrolls to the load buttons not tapped yet.
  static let waitingBoxLead: Int64 = 10_000

  /// The emoji of the note the workload posts for a text's load button (the world's notes draw none).
  static let noteEmoji = "https://emoji.example.com/note.png"

  /// R7: mobile data mode when `mobileDataNow`, and one tap on each kind of load button on screen: a media or preview
  /// box's, an avatar's (the avatar and the name's emoji), and an avatar's on a row whose text draws emoji not loaded
  /// (the text has no button; the avatar's loads them too). What they load applies as a
  /// content-only resolve through the hold, like every result. With the mode on from the launch (odd seeds), each
  /// kind not tapped by `waitingBoxLead` before the mode ends is reached: the list scrolls to the nearest row with that
  /// button, picked from the live list, and taps it (which rows the reading shows follows the OS's text layout). The
  /// world's notes draw no emoji, so for the text's button the workload first posts one that does.
  func followMobileData() {
    let on = mobileDataNow
    let display = ResolverDisplay.shared
    if on != display.mobileData {
      display.mobileData = on
      source.setMobileData(on)
    }
    guard on else { return }
    for kind in WorkloadResolvers.LoadButton.allCases where !resolvers.tapped(kind) {
      tap(kind, in: sim.visibleRows().map(\.rowID))
    }
    guard seed % 2 == 1, !scrolledToWaitingBox,
      worldTime >= HomeWorldPlan.duration / 3 - Self.waitingBoxLead
    else { return }
    scrolledToWaitingBox = true
    for kind in WorkloadResolvers.LoadButton.allCases where !resolvers.tapped(kind) {
      if kind == .text { postEmojiNote() }
      scrollAndTap(kind)
    }
  }

  /// Taps the first `kind` load button of `rows`, as the row's button does. False when none shows.
  @discardableResult
  private func tap(_ kind: WorkloadResolvers.LoadButton, in rows: [TimelineRowID]) -> Bool {
    guard let jobs = rows.lazy.compactMap({ self.waiting(kind, in: $0) }).first else { return false }
    resolvers.count(kind)
    for job in jobs { source.perform(.load(job)) }
    return true
  }

  private func scrollAndTap(_ kind: WorkloadResolvers.LoadButton) {
    let ids = source.rowIDs
    let shown = Set(sim.visibleRows().map(\.rowID))
    let reading = ids.firstIndex { shown.contains($0) } ?? 0
    let nearest = ids.indices.filter { waiting(kind, in: ids[$0]) != nil }.min { abs($0 - reading) < abs($1 - reading) }
    guard let nearest else {
      sim.record(.workloadMissing, "no row has a \(kind) load button in mobile data mode")
      return
    }
    sim.begin("mobile-data-scroll", moving: true)
    scroll(ids[nearest], to: .onScreen)
    sim.begin("mobile-data-tap", moving: false)
    frames(4)
    if !tap(kind, in: sim.visibleRows().map(\.rowID)) {
      sim.record(.workloadMissing, "the row scrolled on screen shows no \(kind) load button")
    }
  }

  /// A home author posts a note newer than every accepted post whose text draws a custom emoji, and the list runs until
  /// it is a row.
  private func postEmojiNote() {
    let now = World.epoch + worldTime / 1000
    let createdAt = max(now + 1, (source.materializer.order.first?.createdAt ?? now) + 1)
    let note = HomeWorldPlan.authors[0].sign(
      createdAt: createdAt, kind: 1, tags: [["emoji", "note", Self.noteEmoji]],
      content: "mobile data :note: \(createdAt)")
    world.publish(note)
    sim.begin("mobile-data-note", moving: false)
    for _ in 0..<180 where source.index(of: HomeTimelineSource.rowID(note.id)) == nil { frames(1) }
  }

  /// The jobs the row's `kind` load button asks for, as the row draws it in mobile data mode; `nil` when it shows none.
  private func waiting(_ kind: WorkloadResolvers.LoadButton, in row: TimelineRowID) -> [ResolveJob]? {
    guard let post = source.post(row) else { return nil }
    let ready = source.pictureReady
    let loadable = HomeTimelineSource.isLoadable
    let jobs: [ResolveJob]
    switch kind {
    case .box: jobs = waitingBox(in: [row]).map { [$0] } ?? []
    case .avatar: jobs = post.waitingForAvatarTap(ready: ready, loadable: loadable)
    case .text:
      // The row draws the text only for a note's own body, not under a content warning's cover.
      guard post.contentWarning == nil, post.text.isEmpty == false else { return nil }
      if case .repost = post.body { return nil }
      guard !HomeEmojiText.waitingForTap(post.text, emoji: post.emoji, ready: ready, loadable: loadable).isEmpty
      else { return nil }
      jobs = post.waitingForAvatarTap(ready: ready, loadable: loadable)
    }
    return jobs.isEmpty ? nil : jobs
  }

  /// The first job of `rows` whose box shows its load button in mobile data mode: a media or link preview picture not
  /// in the cache's memory (the workload has no disk, so one whose cache-only read ran has missed the cache), or a link
  /// page not read yet.
  private func waitingBox(in rows: [TimelineRowID]) -> ResolveJob? {
    let jobs = rows.compactMap(source.post).flatMap {
      $0.resolveJobs(ready: source.pictureReady, loadable: HomeTimelineSource.isLoadable)
    }
    return jobs.first { job in
      switch job {
      case .preview: true
      case .image(let url, let use) where use != .avatar && use != .emoji: resolvers.images.image(url, use) == nil
      default: false
      }
    }
  }
}

extension ResolveScheduler.Command {
  /// Whether it starts something that waits until the list rests.
  var waitsForRest: Bool {
    switch self {
    case .start(let job): job.waitsForRest
    case .lookUpNotes, .lookUpFacts: true
    case .lookUpProfiles, .stop: false
    }
  }
}
