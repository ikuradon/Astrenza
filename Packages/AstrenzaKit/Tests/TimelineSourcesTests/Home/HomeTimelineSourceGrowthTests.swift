import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Content-sized rows": a resolve that changes its row's layout (a link card's here, a media box's in
/// `HomeTimelineSourceMediaGrowthTests`) declares the height change in the batch that applies it, and waits during a
/// momentum, with everything its post gets meanwhile, for the release batch.
@MainActor @Suite(.hangCap)
struct HomeTimelineSourceGrowthTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  private func makeSource(_ page: [Event]) -> (HomeTimelineSource, SourceBatchRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  /// Decision 0002, "Content-sized rows": a read page that changes the link card's layout declares its row's height
  /// change in the batch that applies it (measured there); a page that names nothing keeps the plain card and declares
  /// nothing.
  @Test func aReadPageThatChangesTheLinkCardDeclaresItsRowsHeightChange() {
    let page = "https://example.com/page"
    let other = "https://example.com/other"
    let posts = [Fix.event(alice, 100, content: "see \(page)"), Fix.event(bob, 90, content: "see \(other)")]
    let (source, recorder) = makeSource(posts)
    source.receive(resolved: [.preview(page, LinkPreview(title: "T", image: nil)), .preview(other, nil)])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.updatedIDs == Set(ids(posts)))
    #expect(batch?.heightChanges.count == 1)
    #expect(batch?.heightChanges[ids(posts)[0]] == .some(nil))
  }

  /// A growth that resolves during a momentum waits, with everything its post gets meanwhile, and applies, declared, in
  /// the batch that ends the momentum, with the held top inserts. Content-only resolves of other rows apply at once.
  @Test func aGrowthWaitsForTheMomentumsEndAndAppliesInTheReleaseBatch() {
    let page = "https://example.com/page"
    let post = Fix.event(alice, 100, content: "see \(page)")
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([post, other])
    let hold = FakeHold()
    hold.band = Set(ids([post, other]))
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    let before = recorder.batches.count
    source.receive(resolved: [.preview(page, LinkPreview(title: "T", image: nil))])
    recorder.tick(source)
    source.receive([Fix.profile(alice, 50, name: "Alice"), Fix.profile(bob, 50, name: "Bob")])
    recorder.tick(source)
    source.receive([Fix.event(bob, 300)])
    recorder.tick(source)
    #expect(source.changes.heldCount == 2)
    #expect(recorder.batches.dropFirst(before).allSatisfy { $0.heightChanges.isEmpty && $0.insertedIDs.isEmpty })
    guard case .post(let held)? = source.row(ids([post])[0])?.content,
      case .post(let resolved)? = source.row(ids([other])[0])?.content
    else {
      Issue.record("not post rows")
      return
    }
    #expect(!held.resolved.linkRead && held.profile == nil)
    #expect(resolved.profile?.name == "Bob")
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.count == released + 1)
    let batch = recorder.batches.last
    #expect(batch?.insertedIDs.count == 1)
    #expect(batch?.heightChanges.keys.sorted() == ids([post]))
    #expect(source.changes.heldCount == 0)
    guard case .post(let shown)? = source.row(ids([post])[0])?.content else {
      Issue.record("not a post row")
      return
    }
    #expect(shown.resolved.linkPreview?.title == "T" && shown.profile?.name == "Alice")
  }

  /// A deletion removes a post while its growth is held. With the row on screen its removal waits (R11): the release
  /// batch measures the row, which keeps what it showed. Off screen the removal applies in the release batch, which
  /// then has nothing to measure.
  @Test(arguments: [true, false])
  func aGrowthWhosePostIsDeletedWhileHeldEndsInTheReleaseBatch(onScreen: Bool) {
    let page = "https://example.com/page"
    let post = Fix.event(alice, 100, content: "see \(page)")
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([post, other])
    let hold = FakeHold()
    hold.band = Set(ids([post, other]))
    hold.onScreen = onScreen
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    source.receive(resolved: [.preview(page, LinkPreview(title: "T", image: nil))])
    recorder.tick(source)
    source.receive([Fix.deletion(alice, 200, of: [post.id])])
    recorder.tick(source)
    #expect(source.changes.held.contains { $0.work.growth == post.id })
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    let row = ids([post])[0]
    let batch = recorder.batches.dropFirst(released).first
    if onScreen {
      #expect(batch?.heightChanges.keys.sorted() == [row] && batch?.updatedIDs.contains(row) == true)
      #expect(source.row(row) != nil)
    } else {
      #expect(batch?.removedIDs.contains(row) == true && batch?.heightChanges[row] == nil)
    }
    #expect(source.changes.heldCount == 0)
  }

  /// A list built later (a profile, Home rebuilt after a discovery swap) starts from the pages and picture sizes the
  /// account's lists learned (`HomeLinkMemory`): its first measure has the card at the learned aspect, and the same
  /// page answered again changes no height.
  @Test func aListBuiltLaterStartsFromThePagesAndSizesAnotherLearned() throws {
    let page = "https://example.com/page"
    let picture = "https://img.example.com/og.png"
    let post = Fix.event(alice, 100, content: "see \(page)")
    let links = HomeLinkMemory()
    let (first, firstRecorder) = makeSource([post], links: links)
    let size = try #require(PictureSize(width: 400, height: 400))
    first.receive(resolved: [.preview(page, LinkPreview(title: "T", image: picture)), .pictureSize(picture, size)])
    firstRecorder.tick(first)
    let learned = HomeLinkCardLayout.large(aspect: HomeLinkCardLayout.aspects.lowerBound, title: "T", description: nil)
    #expect(layout(first, post) == learned)
    let (later, recorder) = makeSource([post], links: links)
    #expect(layout(later, post) == learned)
    later.receive(resolved: [.preview(page, LinkPreview(title: "T", image: picture))])
    recorder.tick(later)
    #expect(recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
    // A list without the account's memory starts plain, as a list did before any page was read.
    let (alone, _) = makeSource([post])
    #expect(layout(alone, post) == .plain)
  }

  private func makeSource(_ page: [Event], links: HomeLinkMemory) -> (HomeTimelineSource, SourceBatchRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob])
    source.links = links
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  private func layout(_ source: HomeTimelineSource, _ event: Event) -> HomeLinkCardLayout? {
    guard case .post(let post)? = source.row(HomeTimelineSource.rowID(event.id))?.content else { return nil }
    return HomeTimelineSource.layout(of: post).link
  }
}
