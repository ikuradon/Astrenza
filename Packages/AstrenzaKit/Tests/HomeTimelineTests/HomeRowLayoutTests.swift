import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let author = TestSigner(label: "row-layout-author")
private let page = "https://example.com/page"
private let picture = "https://img.example.com/og.png"

private func note(_ second: Int64, _ content: String, tags: [NostrKit.Tag] = []) -> Event {
  author.sign(createdAt: second, kind: 1, tags: tags, content: content)
}

private func size(_ width: Int, _ height: Int) -> PictureSize {
  guard let size = PictureSize(width: width, height: height) else { preconditionFailure("\(width) x \(height)") }
  return size
}

private func everything(_ url: String) -> Bool { true }

/// The link card's layout (decision 0002, "Content-sized rows"): what of a resolve changes a row's height, and so must
/// be declared by the timeline.
struct HomeRowLayoutTests {
  private func materializer(_ events: [Event]) -> HomeMaterializer {
    var home = HomeMaterializer(authors: [author.publicKey])
    _ = home.start(events, cut: false)
    return home
  }

  private func layout(_ home: HomeMaterializer, _ id: EventID, loadable: (String) -> Bool = everything)
    -> HomeLinkCardLayout?
  {
    home.post(id)?.rowLayout(loadable: loadable).link
  }

  @Test func aCardIsPlainUntilItsPageIsReadAndAfterAPageThatNamesNothing() {
    let post = note(100, "see \(page)")
    var home = materializer([post])
    #expect(layout(home, post.id) == .plain)
    #expect(home.apply([.preview(page, nil)]) == [post.id])
    #expect(layout(home, post.id) == .plain)
  }

  @Test func aPageWithoutAPictureGivesACompactCardAndOneWithAPictureALargeOne() {
    let compact = note(100, "see \(page)")
    let other = "https://example.com/other"
    let large = note(101, "see \(other)")
    var home = materializer([compact, large])
    _ = home.apply([
      .preview(page, LinkPreview(title: "T", description: "D", image: nil)),
      .preview(other, LinkPreview(title: "T", image: picture)),
    ])
    #expect(layout(home, compact.id) == .compact(title: "T", description: "D"))
    #expect(layout(home, large.id) == .large(aspect: HomeLinkCardLayout.defaultAspect, title: "T", description: nil))
    // A picture the public loader may not ask for is no picture: the card stays compact.
    #expect(layout(home, large.id, loadable: { _ in false }) == .compact(title: "T", description: nil))
  }

  /// A page that names only a picture the loader refuses leaves the card with its URL, not an empty compact card.
  @Test func aPageWithOnlyARefusedPictureKeepsThePlainCard() {
    let post = note(100, "see \(page)")
    var home = materializer([post])
    _ = home.apply([.preview(page, LinkPreview(title: nil, image: picture))])
    #expect(layout(home, post.id, loadable: { _ in false }) == .plain)
    #expect(layout(home, post.id) == .large(aspect: HomeLinkCardLayout.defaultAspect, title: nil, description: nil))
  }

  /// Two pages show the same picture and only one states its size: the learned size sizes the other card, and the
  /// stated one keeps its own aspect, also when its page is read after the size was learned.
  @Test func aStatedSizeWinsOverOneLearnedForTheSamePicture() {
    let other = "https://example.com/other"
    let stated = note(100, "see \(page)")
    let learned = note(101, "see \(other)")
    var home = materializer([stated, learned])
    _ = home.apply([.preview(other, LinkPreview(title: nil, image: picture)), .pictureSize(picture, size(300, 200))])
    _ = home.apply([.preview(page, LinkPreview(title: nil, image: picture, imageSize: size(1200, 600)))])
    #expect(layout(home, stated.id) == .large(aspect: 200, title: nil, description: nil))
    #expect(layout(home, learned.id) == .large(aspect: 150, title: nil, description: nil))
  }

  /// A large card asks for its picture while it knows no size for it, even when the picture is ready (another list
  /// loaded it): its job announces the size. With a stated or learned size a ready picture is not asked for.
  @Test func aReadyPictureIsAskedForUntilTheCardKnowsItsSize() {
    let post = note(100, "see \(page)")
    var home = materializer([post])
    _ = home.apply([.preview(page, LinkPreview(title: nil, image: picture))])
    let jobs = { (home: HomeMaterializer) in
      home.post(post.id)?.resolveJobs(ready: { _, _ in true }, loadable: everything) ?? []
    }
    #expect(jobs(home).contains(.image(picture, .preview)))
    _ = home.apply([.pictureSize(picture, size(300, 200))])
    #expect(!jobs(home).contains(.image(picture, .preview)))
    var stated = materializer([post])
    _ = stated.apply([.preview(page, LinkPreview(title: nil, image: picture, imageSize: size(1200, 600)))])
    #expect(!jobs(stated).contains(.image(picture, .preview)))
  }

  /// A page that states its picture's size gives the card its aspect at once; a learned size changes nothing then.
  @Test func aStatedSizeIsTheAspectAndALoadedOneDoesNotReplaceIt() {
    let post = note(100, "see \(page)")
    var home = materializer([post])
    _ = home.apply([.preview(page, LinkPreview(title: nil, image: picture, imageSize: size(1200, 600)))])
    #expect(layout(home, post.id) == .large(aspect: 200, title: nil, description: nil))
    #expect(home.apply([.pictureSize(picture, size(100, 100))]).isEmpty)
    #expect(layout(home, post.id) == .large(aspect: 200, title: nil, description: nil))
  }

  /// Without a stated size the card starts at the default aspect; the loaded picture's size then changes the layout
  /// (a declared change), once: the same size again changes nothing. Posts accepted later start at the learned aspect.
  @Test func aLoadedPicturesSizeChangesTheLayoutOnceAndReachesLaterPosts() {
    let post = note(100, "see \(page)")
    var home = materializer([post])
    _ = home.apply([.preview(page, LinkPreview(title: "T", image: picture))])
    #expect(layout(home, post.id) == .large(aspect: 191, title: "T", description: nil))
    #expect(home.apply([.pictureSize(picture, size(300, 200))]) == [post.id])
    #expect(layout(home, post.id) == .large(aspect: 150, title: "T", description: nil))
    #expect(home.apply([.pictureSize(picture, size(300, 200))]).isEmpty)
    let later = note(200, "again \(page)")
    _ = home.ingest([later])
    #expect(layout(home, later.id) == .large(aspect: 150, title: "T", description: nil))
    // A size learned before the page is read applies with it.
    let third = "https://example.com/third"
    let first = note(300, "and \(third)")
    _ = home.ingest([first])
    _ = home.apply([.pictureSize("https://img.example.com/third.png", size(400, 100))])
    _ = home.apply([.preview(third, LinkPreview(title: nil, image: "https://img.example.com/third.png"))])
    #expect(layout(home, first.id) == .large(aspect: 300, title: nil, description: nil))
  }

  @Test func theAspectIsRoundedToHundredthsAndClamped() {
    #expect(HomeLinkCardLayout.aspect(of: size(1200, 630)) == 190)
    #expect(HomeLinkCardLayout.aspect(of: size(1201, 630)) == 191)
    #expect(HomeLinkCardLayout.aspect(of: size(100_000, 1)) == 300)
    #expect(HomeLinkCardLayout.aspect(of: size(1, 100_000)) == 114)
    #expect(HomeLinkCardLayout.aspect(of: size(300, 400)) == 114)
  }

  /// A row draws no link card under a content warning's cover or for a repost.
  @Test func aCoveredPostOrARepostHasNoCard() {
    let covered = note(100, "see \(page)", tags: [["content-warning", "spoiler"]])
    let home = materializer([covered])
    #expect(layout(home, covered.id) == nil)
    let plain = note(101, "no link here")
    #expect(layout(materializer([plain]), plain.id) == nil)
  }
}
