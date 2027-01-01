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

private let photo = "https://media.example.com/a.jpg"
private let second = "https://media.example.com/b.jpg"

private func imeta(_ url: String, dim: String? = nil, alt: String? = nil) -> NostrKit.Tag {
  NostrKit.Tag(["imeta", "url \(url)"] + (dim.map { ["dim \($0)"] } ?? []) + (alt.map { ["alt \($0)"] } ?? []))
}

/// The media's layout (decision 0002, "Content-sized rows"): a single picture's box from its `imeta dim`, else the size
/// its picture loaded at, else the cap box; a video's from its `dim` or 16:9; a grid's from the event alone.
struct HomeMediaLayoutTests {
  private func post(_ content: String, tags: [NostrKit.Tag] = []) -> HomePost? {
    HomePost(event: note(100, content, tags: tags))
  }

  private func single(_ dim: String?, resolved size: PictureSize? = nil) -> HomeMediaLayout? {
    var post = post(photo, tags: [imeta(photo, dim: dim)])
    post?.resolved.mediaSize = size
    return post?.rowLayout(loadable: everything).media
  }

  @Test func aSinglePicturesBoxComesFromItsDimElseItsLoadedSizeElseTheCap() {
    #expect(single("1200x800") == .single(aspect: 150))
    #expect(single(nil) == .single(aspect: HomeMediaLayout.capAspect))
    #expect(single(nil, resolved: size(1600, 900)) == .single(aspect: 178))
    // A stated `dim` wins: a loaded size never re-sizes it, even a different one (the picture is cropped).
    #expect(single("1200x800", resolved: size(900, 1600)) == .single(aspect: 150))
  }

  @Test func aSinglePicturesAspectIsClampedToTheTallestAndWidestBox() {
    #expect(single("4000x1000") == .single(aspect: 300))
    #expect(single("3500x1000") == .single(aspect: 300))
    #expect(single("3000x1000") == .single(aspect: 300))
    #expect(single("1140x1000") == .single(aspect: 114))
    #expect(single("1000x1000") == .single(aspect: 100))
    #expect(single("750x1000") == .single(aspect: 75))
    #expect(single("570x1000") == .single(aspect: 57))
    #expect(single("300x1000") == .single(aspect: 57))
    #expect(single("1x100000") == .single(aspect: 57))
    #expect(single("100000x1") == .single(aspect: 300))
  }

  /// Only what loses more than a twentieth in the longest box there is: not a phone's own photo, nor a wide screen's.
  @Test func aPictureIsLongWhenNoBoxShowsIt() {
    for (width, height, isLong) in [
      (1179, 2556, true), (600, 3000, true), (4000, 1000, true), (900, 1600, false), (900, 1200, false),
      (1600, 1200, false), (3000, 1000, false),
    ] {
      #expect(HomeMediaLayout.isLong(size(width, height)) == isLong, "\(width)x\(height)")
    }
  }

  /// An event's numbers are untrusted: a side of zero, a negative one, one past `PictureSize.sides` or one that does
  /// not fit an integer is no `dim` (the cap box), never a trap.
  @Test func anUntrustedDimIsNoDim() {
    for dim in [
      "0x100", "100x0", "-100x100", "100x-1", "100001x100", "100x100001", "9223372036854775807x1",
      "1x9223372036854775807", "9223372036854775808x1", "abcx100", "100", "100x100x100", "",
    ] {
      #expect(single(dim) == .single(aspect: HomeMediaLayout.capAspect), "\(dim)")
      #expect(post(photo, tags: [imeta(photo, dim: dim)]).flatMap(\.singlePictureSize) == nil, "\(dim)")
    }
    #expect(HomeMedia(url: photo, isVideo: false, width: 0, height: 10).size == nil)
    #expect(HomeMedia(url: photo, isVideo: false, width: Int.max, height: 10).width == nil)
    #expect(HomeMedia(url: photo, isVideo: false, width: 100_000, height: 1).size == size(100_000, 1))
  }

  @Test func aVideosBoxComesFromItsDimElse16By9AndNeverLearns() {
    let video = "https://media.example.com/v.mp4"
    var post = post(video, tags: [imeta(video, dim: "1000x2000")])
    #expect(post?.rowLayout(loadable: everything).media == .single(aspect: 75))
    post?.resolved.mediaSize = size(100, 100)
    #expect(post?.rowLayout(loadable: everything).media == .single(aspect: 75))
    #expect(post?.singlePictureSize == nil)
    var plain = self.post(video)
    #expect(plain?.rowLayout(loadable: everything).media == .single(aspect: HomeMediaLayout.defaultVideoAspect))
    plain?.resolved.mediaSize = size(100, 100)
    #expect(plain?.rowLayout(loadable: everything).media == .single(aspect: HomeMediaLayout.defaultVideoAspect))
  }

  /// A grid's key is the tiles it shows and, for a landscape pair, the stacked frame: both from the event, so no
  /// resolve changes it.
  @Test func aGridsKeyComesFromTheEventAlone() {
    let urls = (0..<7).map { "https://media.example.com/\($0).jpg" }
    for count in 2...7 {
      var post = post(urls.prefix(count).joined(separator: " "))
      let key = HomeMediaLayout.grid(count: min(count, 4), stacked: nil)
      #expect(post?.rowLayout(loadable: everything).media == key)
      post?.resolved.mediaSize = size(100, 900)
      post?.resolved.picturesReady += 1
      #expect(post?.rowLayout(loadable: everything).media == key)
      #expect(post?.singlePictureSize == nil)
    }
  }

  /// Two pictures whose `dim` shows both landscape stack at the column's width, the frame as tall as both together up
  /// to the cap; portrait, square, mixed or unknown sizes stay side by side in the 16:9 frame.
  @Test func aLandscapePairStacksInAFrameAsTallAsBothUpToTheCap() {
    func pair(_ first: String?, _ other: String?) -> HomeMediaLayout? {
      post("\(photo) \(second)", tags: [imeta(photo, dim: first), imeta(second, dim: other)])?
        .rowLayout(loadable: everything).media
    }
    #expect(pair("3000x1000", "3000x1000") == .grid(count: 2, stacked: 67))
    #expect(pair("3000x1000", "2000x1000") == .grid(count: 2, stacked: 83))
    #expect(pair("1600x900", "1600x900") == .grid(count: 2, stacked: HomeMediaLayout.stackedCap))
    #expect(pair("1001x1000", "1001x1000") == .grid(count: 2, stacked: HomeMediaLayout.stackedCap))
    // The widest and the nearest square `dim` accepts: each row clamped to the widest box, so the key is never zero.
    #expect(pair("100000x1", "100000x1") == .grid(count: 2, stacked: 67))
    #expect(pair("100000x1", "1001x1000") == .grid(count: 2, stacked: HomeMediaLayout.stackedCap))
    #expect(pair("100000x1", "3000x1000") == .grid(count: 2, stacked: 67))
    #expect(pair("1000x1000", "3000x1000") == .grid(count: 2, stacked: nil))
    #expect(pair("900x1600", "3000x1000") == .grid(count: 2, stacked: nil))
    #expect(pair("900x1600", "900x1600") == .grid(count: 2, stacked: nil))
    #expect(pair(nil, "3000x1000") == .grid(count: 2, stacked: nil))
    #expect(pair("0x1000", "3000x1000") == .grid(count: 2, stacked: nil))
    #expect(pair(nil, nil) == .grid(count: 2, stacked: nil))
  }

  @Test func coveredMediaHaveNoLayoutAndATextNoteNone() {
    let covered = post(photo, tags: [imeta(photo, dim: "1200x800"), ["content-warning", "spoiler"]])
    #expect(covered?.rowLayout(loadable: everything).media == nil)
    #expect(post("no media")?.rowLayout(loadable: everything).media == nil)
  }

  /// `imeta alt` is kept for the badge and the viewer, at most 6,000 bytes of it, cut at a scalar; a blank one is none.
  @Test func anAltIsKeptCutAndABlankOneIsNone() {
    #expect(post(photo, tags: [imeta(photo, alt: "a cat")]).flatMap(media)?.alt == "a cat")
    #expect(post(photo, tags: [imeta(photo, alt: "   ")]).flatMap(media)?.alt == nil)
    #expect(post(photo).flatMap(media)?.alt == nil)
    let long = "a" + String(repeating: "あ", count: 2_400)
    let cut = HomeMedia(url: photo, isVideo: false, alt: long).alt
    #expect(cut?.utf8.count == 5_998)
    #expect(long.hasPrefix(cut ?? "-"))
    #expect(HomeMedia(url: photo, isVideo: false, alt: String(repeating: "a", count: 9_000)).alt?.utf8.count == 6_000)
  }

  private func materializer(_ events: [Event]) -> HomeMaterializer {
    var home = HomeMaterializer(authors: [author.publicKey])
    _ = home.start(events, cut: false)
    return home
  }

  /// A loaded picture's size reaches the single pictures without `dim` that show it, once: the first one counts, so no
  /// row grows twice. Never one with `dim`, a grid's cell, a video, nor a post that shows it as something else.
  @Test func aLoadedSizeMarksOnlyTheSinglePicturesWithoutDimOnce() throws {
    let learning = note(100, photo)
    let dimmed = note(101, "\(photo) ", tags: [imeta(photo, dim: "1200x800")])
    let grid = note(102, "\(photo) \(second)")
    let other = note(103, second)
    var home = materializer([learning, dimmed, grid, other])
    #expect(home.apply([.pictureSize(photo, size(400, 300))]) == [learning.id])
    #expect(home.post(learning.id)?.rowLayout(loadable: everything).media == .single(aspect: 133))
    #expect(home.post(dimmed.id)?.rowLayout(loadable: everything).media == .single(aspect: 150))
    #expect(home.post(grid.id)?.resolved.mediaSize == nil)
    #expect(home.post(other.id)?.resolved.mediaSize == nil)
    #expect(home.apply([.pictureSize(photo, size(400, 300))]).isEmpty)
    #expect(home.apply([.pictureSize(photo, size(300, 600))]).isEmpty)
    #expect(home.post(learning.id)?.rowLayout(loadable: everything).media == .single(aspect: 133))
    let video = "https://media.example.com/v.mp4"
    let clip = note(104, video)
    _ = home.ingest([clip])
    #expect(home.apply([.pictureSize(video, size(400, 300))]).isEmpty)
    #expect(home.post(clip.id)?.rowLayout(loadable: everything).media == .single(aspect: 178))
  }

  /// A post accepted after its picture's size was learned (a gap load, a late insert, a list started from the account's
  /// memory) is measured at that size first: it never grows.
  @Test func aPostAcceptedLaterStartsAtTheLearnedSize() {
    var home = materializer([note(100, "plain")])
    _ = home.apply([.pictureSize(photo, size(1600, 900))])
    let later = note(200, photo)
    _ = home.ingest([later])
    #expect(home.post(later.id)?.resolved.mediaSize == size(1600, 900))
    #expect(home.post(later.id)?.rowLayout(loadable: everything).media == .single(aspect: 178))
  }

  /// A single picture without `dim` is asked for while its box knows no size, even when the picture is ready (another
  /// list loaded it): its job announces the size. Once known, or with `dim`, a ready picture is not asked for; a grid's
  /// ready cells and a video never are.
  @Test func aReadySinglePictureIsAskedForUntilItsBoxKnowsItsSize() throws {
    let learning = note(100, photo)
    let dimmed = note(101, "\(photo) ", tags: [imeta(photo, dim: "1200x800")])
    let grid = note(102, "\(photo) \(second)")
    let video = note(103, "https://media.example.com/v.mp4")
    var home = materializer([learning, dimmed, grid, video])
    func images(_ id: EventID, loadable: (String) -> Bool = everything) -> [ResolveJob] {
      (home.post(id)?.resolveJobs(ready: { _, _ in true }, loadable: loadable) ?? []).filter {
        if case .image = $0 { true } else { false }
      }
    }
    #expect(images(learning.id) == [.image(photo, .media)])
    #expect(images(learning.id, loadable: { _ in false }).isEmpty)
    #expect(images(dimmed.id).isEmpty)
    #expect(images(grid.id).isEmpty)
    #expect(images(video.id).isEmpty)
    _ = home.apply([.pictureSize(photo, size(400, 300))])
    #expect(images(learning.id).isEmpty)
  }

  private func media(_ post: HomePost) -> HomeMedia? {
    if case .media(let media) = post.body { return media.first }
    return nil
  }
}
