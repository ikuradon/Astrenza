import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Reposts": a repost draws its stored target as a full post, quote card included, under a strip. The
/// target arriving, changing its layout or going is a declared height change of the repost's row, held during a
/// momentum like every growth.
@MainActor @Suite(.hangCap)
struct HomeRepostSourceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  let carol = Fix.key(3)
  let dave = Fix.key(4)

  /// The lookup of the note a repost's target quotes goes with that card's hints, as a quote card's does.
  @Test func theHintsOfTheTargetsQuoteCardGoWithItsLookup() throws {
    let quoted = Fix.event(dave, 20)
    let target = Fix.event(carol, 50, tags: [["q", quoted.id.hex, "wss://hint.example.com", dave.hex]], content: "q")
    let shared = Fix.event(alice, 100, kind: 6, tags: [["e", target.id.hex], ["p", carol.hex]])
    var home = HomeMaterializer(authors: [alice])
    _ = home.start([shared], context: [target], cut: false)
    let post = try #require(home.post(shared.id))
    let hints = HomeTimelineSource.noteHints(of: [post])
    #expect(Array(hints.keys) == [quoted.postName])
    #expect(hints[quoted.postName]?.author == dave)
    #expect(hints[quoted.postName]?.referencing == [target.id])
  }

  private func makeSource(_ page: [Event], mutant: HomeTimelineMutant? = nil) -> (
    HomeTimelineSource, SourceBatchRecorder
  ) {
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  private func repost(of target: Event, at second: Int64 = 100, by author: PublicKey? = nil) -> Event {
    Fix.event(author ?? alice, second, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]])
  }

  /// The layout of the repost a row shows: the placeholder, or its target drawn as a post.
  private func repostLayout(_ source: HomeTimelineSource, _ event: Event) -> HomeRepostLayout? {
    guard case .post(let post)? = source.row(HomeTimelineSource.rowID(event.id))?.content else { return nil }
    return HomeTimelineSource.layout(of: post).repost
  }

  private func isDrawn(_ source: HomeTimelineSource, _ event: Event) -> Bool {
    if case .post = repostLayout(source, event) { return true }
    return false
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  private func size(_ width: Int, _ height: Int) -> PictureSize {
    guard let size = PictureSize(width: width, height: height) else { preconditionFailure("\(width) x \(height)") }
    return size
  }

  /// A target stored after its repost showed replaces the placeholder: the repost's row declares its height change in
  /// the batch that applies it. The `repostGrowthUndeclared` mutant leaves it undeclared.
  @Test(arguments: [nil, HomeTimelineMutant.repostGrowthUndeclared])
  func aTargetStoredLaterDeclaresItsRepostsHeightChange(mutant: HomeTimelineMutant?) {
    let target = Fix.event(carol, 50, content: "the reposted note")
    let shared = repost(of: target)
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([shared, other], mutant: mutant)
    #expect(repostLayout(source, shared) == .placeholder)
    let before = recorder.batches.count
    source.receive([target])
    recorder.tick(source)
    let batch = recorder.batches.dropFirst(before).first
    #expect(batch?.updatedIDs.contains(ids([shared])[0]) == true)
    #expect(isDrawn(source, shared))
    if mutant == nil {
      #expect(batch?.heightChanges.keys.sorted() == ids([shared]))
      #expect(batch?.heightChanges[ids([shared])[0]] == .some(nil))
    } else {
      #expect(batch?.heightChanges.isEmpty == true)
    }
  }

  /// A lookup that ends without the target ("not found", then "failed" for another) keeps the placeholder's size: its
  /// line changes, its height does not.
  @Test func aTargetNotFoundOrFailedDeclaresNothing() {
    let missing = Fix.event(carol, 50)
    let failing = Fix.event(dave, 40)
    let first = repost(of: missing)
    let second = repost(of: failing, at: 95)
    let (source, recorder) = makeSource([first, second])
    let before = recorder.batches.count
    source.receive(resolved: [.notes(notFound: [missing.postName], failed: [failing.postName])])
    recorder.tick(source)
    let after = recorder.batches.dropFirst(before)
    #expect(after.contains { $0.updatedIDs.contains(ids([first])[0]) })
    #expect(after.allSatisfy { $0.heightChanges.isEmpty })
    #expect(repostLayout(source, first) == .placeholder)
    #expect(repostLayout(source, second) == .placeholder)
    guard case .post(let post)? = source.row(ids([first])[0])?.content else {
      Issue.record("not a post row")
      return
    }
    #expect(post.card?.state == .notFound)
  }

  /// The drawn target's link page and the size of its single picture without `dim` change the repost's layout, declared
  /// like the same changes of a post's own row.
  @Test func theDrawnTargetsLinkAndPictureSizeDeclareTheRepostsChange() {
    let page = "https://news.example.com/story"
    let photo = "https://media.example.com/a.jpg"
    let linking = Fix.event(carol, 50, content: "read \(page)")
    let picturing = Fix.event(dave, 40, content: photo)
    let first = repost(of: linking)
    let second = repost(of: picturing, at: 95)
    let (source, recorder) = makeSource([first, second])
    source.receive([linking, picturing])
    recorder.tick(source)
    #expect(isDrawn(source, first) && isDrawn(source, second))
    let drawn = recorder.batches.count
    source.receive(resolved: [.preview(page, LinkPreview(title: "T", image: nil))])
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(drawn).first?.heightChanges.keys.sorted() == ids([first]))
    let linked = recorder.batches.count
    source.receive(resolved: [.pictureSize(photo, size(1600, 900)), .image(photo, .media)])
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(linked).first?.heightChanges.keys.sorted() == ids([second]))
    guard case .post(let target)? = repostLayout(source, second) else {
      Issue.record("the target is not drawn")
      return
    }
    #expect(target.media == .single(aspect: 178))
  }

  /// The target's author deletes it after it showed: the repost's row goes back to the placeholder, a declared change.
  @Test func aTargetDeletedAfterItShowedDeclaresItsRepostsChange() {
    let target = Fix.event(carol, 50)
    let shared = repost(of: target)
    let (source, recorder) = makeSource([shared])
    source.receive([target])
    recorder.tick(source)
    #expect(isDrawn(source, shared))
    let shown = recorder.batches.count
    source.receive([Fix.deletion(carol, 300, of: [target.id])])
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(shown).first?.heightChanges.keys.sorted() == ids([shared]))
    #expect(repostLayout(source, shared) == .placeholder)
  }

  /// Two reposts whose targets the same store batch brings declare both rows' changes in one batch.
  @Test func twoTargetsInOneStoreBatchDeclareBothRowsInOneBatch() {
    let first = Fix.event(carol, 50)
    let second = Fix.event(dave, 40)
    let reposts = [repost(of: first), repost(of: second, at: 95, by: bob)]
    let (source, recorder) = makeSource(reposts)
    let before = recorder.batches.count
    source.receive([first, second])
    recorder.tick(source)
    let after = recorder.batches.dropFirst(before)
    #expect(after.count == 1)
    #expect(after.first?.heightChanges.keys.sorted() == ids(reposts).sorted())
  }

  /// A target that arrives during a momentum waits, with everything the repost gets meanwhile, and applies, declared,
  /// in the batch that ends the momentum, with the held top insert. The `repostGrowthIgnoresHold` mutant applies it at
  /// once, while the list decelerates.
  @Test(arguments: [nil, HomeTimelineMutant.repostGrowthIgnoresHold])
  func aTargetWaitsForTheMomentumsEndAndAppliesInTheReleaseBatch(mutant: HomeTimelineMutant?) {
    let target = Fix.event(carol, 50)
    let shared = repost(of: target)
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([shared, other], mutant: mutant)
    let hold = FakeHold()
    hold.band = Set(ids([shared, other]))
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    let before = recorder.batches.count
    source.receive([target])
    recorder.tick(source)
    source.receive([Fix.profile(alice, 50, name: "Alice")])
    recorder.tick(source)
    source.receive([Fix.event(bob, 300)])
    recorder.tick(source)
    let moving = recorder.batches.dropFirst(before)
    if mutant != nil {
      #expect(moving.contains { $0.heightChanges.keys.contains(ids([shared])[0]) })
      #expect(isDrawn(source, shared))
      return
    }
    #expect(moving.allSatisfy { $0.heightChanges.isEmpty && $0.insertedIDs.isEmpty })
    #expect(source.changes.heldCount == 2)
    #expect(repostLayout(source, shared) == .placeholder)
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.count == released + 1)
    let batch = recorder.batches.last
    #expect(batch?.insertedIDs.count == 1)
    #expect(batch?.heightChanges.keys.sorted() == ids([shared]))
    #expect(source.changes.heldCount == 0)
    #expect(isDrawn(source, shared))
    guard case .post(let post)? = source.row(ids([shared])[0])?.content else {
      Issue.record("not a post row")
      return
    }
    #expect(post.profile?.name == "Alice")
  }

  /// During a drag (a finger on the list, no momentum) a target applies at once, declared.
  @Test func aTargetDuringADragAppliesAtOnce() {
    let target = Fix.event(carol, 50, content: String(repeating: "a long reposted note ", count: 60))
    let shared = repost(of: target)
    let (source, recorder) = makeSource([shared])
    let hold = FakeHold()
    hold.band = Set(ids([shared]))
    source.growthHold = hold
    hold.tracking = true
    recorder.tick(source)
    source.receive([target])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.keys.sorted() == ids([shared]))
    #expect(source.changes.heldCount == 0)
    #expect(isDrawn(source, shared))
  }

  /// A deletion removes a repost while its target's growth is held, its row on screen: the removal waits (R11) and the
  /// release batch measures the row, which keeps the placeholder it showed.
  @Test func aRepostDeletedWhileItsTargetIsHeldIsMeasuredInTheReleaseBatch() {
    let target = Fix.event(carol, 50)
    let shared = repost(of: target)
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([shared, other])
    let hold = FakeHold()
    hold.band = Set(ids([shared, other]))
    hold.onScreen = true
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    source.receive([target])
    recorder.tick(source)
    source.receive([Fix.deletion(alice, 200, of: [shared.id])])
    recorder.tick(source)
    #expect(source.changes.held.contains { $0.work.growth == shared.id })
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    let row = ids([shared])[0]
    let batch = recorder.batches.dropFirst(released).first
    #expect(batch?.heightChanges.keys.sorted() == [row] && batch?.updatedIDs.contains(row) == true)
    #expect(repostLayout(source, shared) == .placeholder)
  }

  /// A relaunch restores a repost whose target is not stored yet: the restore keeps the repost's row, and the target
  /// that arrives later is a declared change of that row, never a new restore.
  @Test func aRestoredRepostKeepsItsRestoreWhenItsTargetArrives() {
    let target = Fix.event(carol, 50)
    let page = [Fix.event(bob, 300), repost(of: target, at: 200), Fix.event(bob, 100)]
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    let order = HomeOrder(createdAt: page[1].createdAt, id: page[1].id)
    source.restore(HomeRestore(saved: HomeSavedPosition(post: page[1].id, offset: -12, marker: nil), order: order))
    recorder.tick(source)
    let anchor = TimelineAnchor(rowID: ids([page[1]])[0], offset: -12)
    #expect(source.pendingRestore == anchor)
    let before = recorder.batches.count
    source.receive([target])
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(before).first?.heightChanges.keys.sorted() == ids([page[1]]))
    #expect(source.pendingRestore == anchor && source.pendingRestoreHolds)
    #expect(isDrawn(source, page[1]))
  }
}
