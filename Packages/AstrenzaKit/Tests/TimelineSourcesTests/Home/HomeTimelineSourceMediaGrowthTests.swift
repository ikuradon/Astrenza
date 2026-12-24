import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Decision 0002, "Content-sized rows": a single picture without `imeta dim` takes its box at the size its picture
/// loads at, a declared height change in the batch that applies it, held during a momentum like a link card's.
@MainActor @Suite(.hangCap)
struct HomeTimelineSourceMediaGrowthTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  private let photo = "https://media.example.com/a.jpg"

  private func makeSource(
    _ page: [Event], mutant: HomeTimelineMutant? = nil, links: HomeLinkMemory? = nil
  ) -> (HomeTimelineSource, SourceBatchRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    if let links { source.links = links }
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

  /// A picture loaded again (a reload of the same bytes) announces the size its box learned, and that declares nothing.
  @Test func theSameSizeAnnouncedAgainDeclaresNothing() {
    let learning = Fix.event(alice, 100, content: photo)
    let (source, recorder) = makeSource([learning])
    source.receive(resolved: [.pictureSize(photo, size(2350, 2000)), .image(photo, .media)])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.keys.sorted() == ids([learning]))
    let learned = recorder.batches.count
    source.receive(resolved: [.pictureSize(photo, size(2350, 2000)), .image(photo, .media)])
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(learned).allSatisfy { $0.heightChanges.isEmpty })
    #expect(mediaLayout(source, learning) == .single(aspect: 118))
  }

  /// A single picture without `imeta dim` that loads at a size of another aspect than the cap box declares its row's
  /// height change in the batch that applies it, a smaller one too; a size of the same aspect after rounding, a picture
  /// with `dim` and a grid declare nothing, and neither does another size of a picture whose size is known. The `mediaGrowthUndeclared` mutant leaves it undeclared.
  @Test(arguments: [nil, HomeTimelineMutant.mediaGrowthUndeclared])
  func aLearnedMediaSizeDeclaresItsRowsHeightChange(mutant: HomeTimelineMutant?) {
    let (second, third) = ("https://media.example.com/b.jpg", "https://media.example.com/c.jpg")
    let learning = Fix.event(alice, 100, content: photo)
    let same = Fix.event(alice, 95, content: third)
    let dimmed = Fix.event(bob, 90, tags: [["imeta", "url \(second)", "dim 300x200"]], content: second)
    let grid = Fix.event(bob, 80, content: "\(photo) \(second)")
    let (source, recorder) = makeSource([learning, same, dimmed, grid], mutant: mutant)
    #expect(mediaLayout(source, learning) == .single(aspect: HomeMediaLayout.capAspect))
    source.receive(resolved: [
      .pictureSize(third, size(1140, 1000)), .image(third, .media), .pictureSize(second, size(100, 100)),
    ])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.isEmpty == true, "the same aspect after rounding: content only")
    source.receive(resolved: [.pictureSize(photo, size(1600, 900))])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.updatedIDs.contains(ids([learning])[0]) == true)
    #expect(mediaLayout(source, learning) == .single(aspect: 178))
    #expect(mediaLayout(source, dimmed) == .single(aspect: 150))
    let grown = recorder.batches.count
    source.receive(resolved: [.pictureSize(photo, size(900, 1600)), .image(photo, .media)])
    recorder.tick(source)
    #expect(mediaLayout(source, learning) == .single(aspect: 178), "a row grew twice")
    #expect(recorder.batches.dropFirst(grown).allSatisfy { $0.heightChanges.isEmpty })
    if mutant == nil {
      #expect(batch?.heightChanges.keys.sorted() == ids([learning]))
      #expect(batch?.heightChanges[ids([learning])[0]] == .some(nil))
    } else {
      #expect(batch?.heightChanges.isEmpty == true)
    }
  }

  /// What the picture server said ahead enters like a loaded picture's size: declared, once, and a grid's blurhashes
  /// change no height.
  @Test func aSizeKnownAheadIsDeclaredAndThePictureThenChangesNothing() {
    let second = "https://media.example.com/b.jpg"
    let post = Fix.event(alice, 100, content: photo)
    let grid = Fix.event(bob, 80, content: "\(photo) \(second)")
    let (source, recorder) = makeSource([post, grid])
    let facts = PictureFacts(size: size(1600, 900), blurhash: Blurhash("LEHV6nWB2yk8pyo0adR*.7kCMdnj"))
    source.receive(resolved: [.facts([photo: facts, second: facts])])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.keys.sorted() == ids([post]))
    #expect(recorder.batches.last?.updatedIDs.contains(ids([grid])[0]) == true)
    #expect(mediaLayout(source, post) == .single(aspect: 178))
    let known = recorder.batches.count
    source.receive(resolved: [.pictureSize(photo, size(1601, 900)), .image(photo, .media)])
    recorder.tick(source)
    #expect(recorder.batches.dropFirst(known).allSatisfy { $0.heightChanges.isEmpty })
    #expect(mediaLayout(source, post) == .single(aspect: 178))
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

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }
}
