import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Content-sized rows": a resolve that changes its row's layout (a link card's, or a single picture's
/// box) declares the height change in the batch that applies it, and waits during a momentum, with everything its post
/// gets meanwhile, for the release batch.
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

  // MARK: Media

  private let photo = "https://media.example.com/a.jpg"

  private func makeSource(_ page: [Event], mutant: HomeTimelineMutant?) -> (HomeTimelineSource, SourceBatchRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    let recorder = SourceBatchRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  private func size(_ width: Int, _ height: Int) -> PictureSize {
    guard let size = PictureSize(width: width, height: height) else { preconditionFailure("\(width) x \(height)") }
    return size
  }

  private func mediaLayout(_ source: HomeTimelineSource, _ event: Event) -> HomeMediaLayout? {
    guard case .post(let post)? = source.row(HomeTimelineSource.rowID(event.id))?.content else { return nil }
    return HomeTimelineSource.layout(of: post).media
  }

  /// A single picture without `imeta dim` that loads at a size of another aspect than the cap box declares its row's
  /// height change in the batch that applies it, a smaller one too; a size of the same aspect after rounding, a picture
  /// with `dim` and a grid declare nothing. The `mediaGrowthUndeclared` mutant leaves it undeclared.
  @Test(arguments: [nil, HomeTimelineMutant.mediaGrowthUndeclared])
  func aLearnedMediaSizeDeclaresItsRowsHeightChange(mutant: HomeTimelineMutant?) {
    let second = "https://media.example.com/b.jpg"
    let learning = Fix.event(alice, 100, content: photo)
    let dimmed = Fix.event(bob, 90, tags: [["imeta", "url \(second)", "dim 300x200"]], content: second)
    let grid = Fix.event(bob, 80, content: "\(photo) \(second)")
    let (source, recorder) = makeSource([learning, dimmed, grid], mutant: mutant)
    #expect(mediaLayout(source, learning) == .single(aspect: HomeMediaLayout.capAspect))
    source.receive(resolved: [
      .pictureSize(photo, size(1140, 1000)), .image(photo, .media), .pictureSize(second, size(100, 100)),
    ])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.isEmpty == true, "the same aspect after rounding: content only")
    source.receive(resolved: [.pictureSize(photo, size(1600, 900))])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.updatedIDs.contains(ids([learning])[0]) == true)
    #expect(mediaLayout(source, learning) == .single(aspect: 178))
    #expect(mediaLayout(source, dimmed) == .single(aspect: 150))
    if mutant == nil {
      #expect(batch?.heightChanges.keys.sorted() == ids([learning]))
      #expect(batch?.heightChanges[ids([learning])[0]] == .some(nil))
    } else {
      #expect(batch?.heightChanges.isEmpty == true)
    }
  }

  /// A media growth that resolves during a momentum waits, with everything its post gets meanwhile, and applies,
  /// declared, in the batch that ends the momentum, with the held top insert. The `mediaGrowthIgnoresHold` mutant
  /// applies it at once, while the list decelerates.
  @Test(arguments: [nil, HomeTimelineMutant.mediaGrowthIgnoresHold])
  func aMediaGrowthWaitsForTheMomentumsEndAndAppliesInTheReleaseBatch(mutant: HomeTimelineMutant?) {
    let post = Fix.event(alice, 100, content: photo)
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([post, other], mutant: mutant)
    let hold = FakeHold()
    hold.band = Set(ids([post, other]))
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    let before = recorder.batches.count
    source.receive(resolved: [.pictureSize(photo, size(300, 400)), .image(photo, .media)])
    recorder.tick(source)
    source.receive([Fix.profile(alice, 50, name: "Alice")])
    recorder.tick(source)
    source.receive([Fix.event(bob, 300)])
    recorder.tick(source)
    let moving = recorder.batches.dropFirst(before)
    if mutant != nil {
      #expect(moving.contains { $0.heightChanges.keys.contains(ids([post])[0]) })
      #expect(mediaLayout(source, post) == .single(aspect: 75))
      return
    }
    #expect(moving.allSatisfy { $0.heightChanges.isEmpty && $0.insertedIDs.isEmpty })
    #expect(source.changes.heldCount == 2)
    #expect(mediaLayout(source, post) == .single(aspect: HomeMediaLayout.capAspect))
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.count == released + 1)
    let batch = recorder.batches.last
    #expect(batch?.insertedIDs.count == 1)
    #expect(batch?.heightChanges.keys.sorted() == ids([post]))
    #expect(source.changes.heldCount == 0)
    #expect(mediaLayout(source, post) == .single(aspect: 75))
    guard case .post(let shown)? = source.row(ids([post])[0])?.content else {
      Issue.record("not a post row")
      return
    }
    #expect(shown.profile?.name == "Alice")
  }

  /// During a drag (a finger on the list, no momentum) a media growth applies at once, declared.
  @Test func aMediaGrowthDuringADragAppliesAtOnce() {
    let post = Fix.event(alice, 100, content: photo)
    let (source, recorder) = makeSource([post], mutant: nil)
    let hold = FakeHold()
    hold.band = Set(ids([post]))
    source.growthHold = hold
    hold.tracking = true
    recorder.tick(source)
    source.receive(resolved: [.pictureSize(photo, size(300, 100))])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.keys.sorted() == ids([post]))
    #expect(source.changes.heldCount == 0)
    #expect(mediaLayout(source, post) == .single(aspect: 300))
  }

  /// A deletion removes a post while its media growth is held, its row on screen: the removal waits (R11) and the
  /// release batch measures the row, which keeps what it showed.
  @Test func aMediaGrowthWhosePostIsDeletedWhileHeldIsMeasuredInTheReleaseBatch() {
    let post = Fix.event(alice, 100, content: photo)
    let other = Fix.event(bob, 90)
    let (source, recorder) = makeSource([post, other], mutant: nil)
    let hold = FakeHold()
    hold.band = Set(ids([post, other]))
    hold.onScreen = true
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    source.receive(resolved: [.pictureSize(photo, size(300, 100))])
    recorder.tick(source)
    source.receive([Fix.deletion(alice, 200, of: [post.id])])
    recorder.tick(source)
    #expect(source.changes.held.contains { $0.work.growth == post.id })
    hold.decelerating = false
    let released = recorder.batches.count
    recorder.tick(source)
    let row = ids([post])[0]
    let batch = recorder.batches.dropFirst(released).first
    #expect(batch?.heightChanges.keys.sorted() == [row] && batch?.updatedIDs.contains(row) == true)
    #expect(mediaLayout(source, post) == .single(aspect: HomeMediaLayout.capAspect))
  }

  /// A list built later starts from the media sizes another list learned: its first measure has the box at the learned
  /// aspect, and the same size announced again changes no height.
  @Test func aListBuiltLaterMeasuresALearnedMediaSizeFirst() {
    let post = Fix.event(alice, 100, content: photo)
    let links = HomeLinkMemory()
    let (first, firstRecorder) = makeSource([post], links: links)
    first.receive(resolved: [.pictureSize(photo, size(400, 300)), .image(photo, .media)])
    firstRecorder.tick(first)
    #expect(mediaLayout(first, post) == .single(aspect: 133))
    let (later, recorder) = makeSource([post], links: links)
    #expect(mediaLayout(later, post) == .single(aspect: 133))
    later.receive(resolved: [.pictureSize(photo, size(400, 300)), .image(photo, .media)])
    recorder.tick(later)
    #expect(recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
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
