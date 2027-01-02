import HTTPFetch
import HomeTimeline
import ResolverCore
import Resolvers
import SwiftUI
import Synchronization
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The full-screen viewer's pages in a window, and the boxes of the lists its pictures come from (docs/spec.md, "A post
/// in a list"). Nothing here plays a video.
@MainActor
@Suite(.serialized, .hangCap)
struct ViewerStageTests {
  /// The phone is turned while the second of three pictures is shown: it is still that one, whole, in the middle of the
  /// screen, and nobody asked for another.
  @Test func theShownPictureStaysWhenThePhoneIsTurned() throws {
    let display = ResolverDisplay.shared
    let saved = display.images
    defer { display.images = saved }
    let images = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { (_, _) -> Data? in nil }
    display.images = images
    let media = MediaViewerTests.media("a.jpg", "b.jpg", "c.jpg")
    let photo = try #require(FixturePictures.photo(2).flatMap { ImageThumbnail.decode($0, maximumPixelSize: 1320) })
    for item in media { images.keep(photo, for: item.url, .media) }
    let item = try #require(MediaViewerItem(media: media, tapped: 1))
    var paged = 0
    let stage = ViewerStageView(item, route: nil) { if case .paged = $0 { paged += 1 } }
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.addSubview(stage)
    window.isHidden = false
    defer { window.isHidden = true }
    let room = UIEdgeInsets(top: 20, left: 60, bottom: 20, right: 60)
    for size in [CGSize(width: 402, height: 874), CGSize(width: 874, height: 402), CGSize(width: 402, height: 874)] {
      stage.frame = CGRect(origin: .zero, size: size)
      stage.show(item, nil, room: room, showsButtons: false)
      stage.layoutIfNeeded()
      let page = try #require(stage.page)
      #expect(page.media == media[1])
      let shown = page.convert(try #require(page.shown), to: stage)
      let screen = stage.bounds.inset(by: room)
      #expect(screen.insetBy(dx: -0.5, dy: -0.5).contains(shown), "\(size): \(shown)")
      #expect(abs(shown.midX - screen.midX) < 0.5 && abs(shown.midY - screen.midY) < 0.5, "\(size): \(shown)")
      #expect(abs(shown.width - screen.width) < 0.5 || abs(shown.height - screen.height) < 0.5, "\(size): \(shown)")
    }
    #expect(paged == 0)
  }

  /// The planet turns over the blurred picture, in the picture's own place, until it is there; a symbol stands for one
  /// that does not come.
  @Test func thePlanetStandsForAPictureOnItsWay() async throws {
    let display = ResolverDisplay.shared
    let saved = display.images
    defer { display.images = saved }
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let held = Task { for await _ in gate {} }
    display.images = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { (_, _) -> Data? in
      await held.value
      return nil
    }
    let media = HomeMedia(
      url: MediaViewerTests.host + "late.jpg", isVideo: false, width: 1_600, height: 800, blurhash: Blurhash("00NYjj"))
    let page = ViewerPicture(media, route: nil)
    page.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    func hasPlanet() -> Bool { page.subviews.contains { $0 is LoadingPlanetView && !$0.isHidden } }
    func images() -> [UIImageView] {
      page.subviews.compactMap { $0 as? UIImageView }.filter { $0.image != nil && !$0.isHidden }
    }
    page.isOnScreen = true
    page.layoutIfNeeded()
    let place = CGRect(x: 0, y: 300, width: 400, height: 200)
    #expect(hasPlanet() && images().map(\.frame) == [place] && page.shown == place)
    open.finish()
    await eventually { !hasPlanet() }
    #expect(images().map { $0.image?.isSymbolImage } == [true] && page.shown == nil)
  }

  /// The lists take no more than 8 MiB, the full screen 20: what is too large for it as well says so.
  @Test func anOriginalThatIsTooLargeIsSaid() async throws {
    let display = ResolverDisplay.shared
    let saved = display.images
    defer { display.images = saved }
    let asked = Mutex<[Int]>([])
    display.images = ImageCache(
      pixelSizes: ImageCache.appPixelSizes, directory: nil,
      download: { _, most in
        asked.withLock { $0.append(most) }
        return .tooLarge
      })
    let page = ViewerPicture(HomeMedia(url: MediaViewerTests.host + "huge.jpg", isVideo: false), route: nil)
    var told: [OriginalProblem?] = []
    page.told = { told.append($0) }
    page.isOnScreen = true
    await eventually { !told.isEmpty }
    #expect(told == [.tooLarge] && asked.withLock { $0 } == [8 << 20, 20 << 20])
  }

  /// A long press offers to keep the picture that is shown, and not beside it. A picture of a post that is being written
  /// has no address, and nothing to keep.
  @Test func aLongPressOnThePictureHasItsMenu() throws {
    let display = ResolverDisplay.shared
    let saved = display.images
    defer { display.images = saved }
    let images = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { (_, _) -> Data? in nil }
    display.images = images
    let photo = try #require(FixturePictures.photo(2).flatMap { ImageThumbnail.decode($0, maximumPixelSize: 1320) })
    let media = MediaViewerTests.media("a.jpg")
    images.keep(photo, for: media[0].url, .media)
    func hasMenu(_ item: MediaViewerItem?, at part: CGFloat) throws -> Bool {
      let stage = ViewerStageView(try #require(item), route: nil) { _ in }
      stage.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
      stage.show(stage.item, nil, room: .zero, showsButtons: false)
      stage.layoutIfNeeded()
      let menu = try #require(stage.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
      let place = CGPoint(x: 201, y: 874 * part)
      return stage.contextMenuInteraction(menu, configurationForMenuAtLocation: place) != nil
    }
    let shown = MediaViewerItem(media: media, tapped: 0)
    #expect(try hasMenu(shown, at: 0.5) && !hasMenu(shown, at: 0.01))
    let drafted = MediaViewerItem(media: [HomeMedia(url: "", isVideo: false)], tapped: 0, drafted: [photo])
    #expect(try !hasMenu(drafted, at: 0.5))
  }

  /// The list still loads the picture that is opened, and the viewer loads it too: each planet shows its own load, and
  /// the end of one puts out no dot of the other.
  @Test func theListAndTheViewerEachShowTheirOwnLoad() async throws {
    let display = ResolverDisplay.shared
    let saved = display.images
    defer { display.images = saved }
    // The list's, a page's that is left, and another page's.
    let parts = [0.75, 0.5, 0.25]
    let gates = parts.map { _ in AsyncStream.makeStream(of: Void.self) }
    let told = Mutex(0)
    let over = Mutex(0)
    let images = ImageCache(
      pixelSizes: ImageCache.appPixelSizes, directory: nil, ended: ImageCache.tellDisplay,
      arriving: { PictureArrivals.shared.hears(of: $0, $1) },
      download: { _, _ in
        let load = told.withLock { $0 }
        LoadProgress.went(parts[load])
        told.withLock { $0 += 1 }
        for await _ in gates[load].stream {}
        over.withLock { $0 += 1 }
        return .failed
      })
    display.images = images
    /// What the loads told by now has arrived.
    func heard() async {
      for _ in 0..<100 { await Task.yield() }
      await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
    let media = HomeMedia(url: MediaViewerTests.host + "both.jpg", isVideo: false)
    func part(_ page: ViewerPicture) -> Double? {
      page.updateProperties()
      return page.subviews.lazy.compactMap { $0 as? LoadingPlanetView }.first?.part
    }
    let list = Task { await images.loadOutcome(media.url, .media) }
    await eventually { told.withLock { $0 } == 1 }
    let left = ViewerPicture(media, route: nil)
    left.isOnScreen = true
    await eventually { told.withLock { $0 } == 2 }
    await heard()
    #expect(part(left) == 0.5)
    left.isOnScreen = false
    await eventually { over.withLock { $0 } == 1 }
    await heard()
    #expect(PictureArrivals.shared.share(of: media.url, .media)?.part == 0.75, "the list's dots went out")
    let page = ViewerPicture(media, route: nil)
    page.isOnScreen = true
    await eventually { told.withLock { $0 } == 3 }
    gates[0].continuation.finish()
    _ = await list.value
    await heard()
    #expect(part(page) == 0.25 && PictureArrivals.shared.share(of: media.url, .media) == nil)
    gates[2].continuation.finish()
    await eventually { over.withLock { $0 } == 3 }
  }

  /// The post says nothing of its three pictures, the preview server knew them: the viewer shows them blurred too, and
  /// each still goes back to its own box, although three wide ones would be another grid.
  @Test func whatTheListLearnedOfAPictureGoesToTheViewerAndItsBoxStays() async throws {
    let urls = Array(HomeMediaViewTests.urls.prefix(3))
    var home = HomeMaterializer(authors: [HomeMediaViewTests.author])
    let event = HomeFixtures.event(HomeMediaViewTests.author, 100, content: urls.joined(separator: " "))
    _ = home.start([event], cut: false)
    let size = try #require(PictureSize(width: 1_600, height: 900))
    let blurhash = try #require(Blurhash("00NYjj"))
    let known = PictureFacts(size: size, blurhash: blurhash)
    _ = home.apply([.facts(Dictionary(uniqueKeysWithValues: urls.map { ($0, known) }))])
    let post = try #require(home.post(event.id))
    let media = HomeMediaViewTests.media(post)
    let item = try #require(
      MediaViewerItem(media: media, tapped: 1, place: MediaPlace(row: post.id, post: post.id))
    ).knowing(post)
    #expect(item.media.map(\.size) == [size, size, size])
    #expect(item.media.map(\.blurhash) == [blurhash, blurhash, blurhash])
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    (display.images, display.mobileData) = (nil, false)
    let window = try HomeLatePictureTests.window(
      showing: UIHostingController(rootView: HomeMediaView(post: post, media: media)))
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    await eventually { MediaBoxes.shared.box(of: item) != nil }
    // At the right of the tall first one.
    #expect(try #require(MediaBoxes.shared.box(of: item)).minX > window.bounds.midX)
  }

  /// The box in the list is empty while the viewer has its picture, and never afterwards.
  @Test func theListHasItsPictureBackWhenTheViewerIsClosed() throws {
    let post = try HomeMediaViewTests.post(HomeMediaViewTests.urls.prefix(2).joined(separator: " "))
    let place = MediaPlace(row: post.id, post: post.id)
    let boxes = MediaBoxes.shared
    let viewer = MediaViewerPresenter(videos: MediaViewerTests.Asked().parts())
    viewer.open(try #require(MediaViewerItem(media: HomeMediaViewTests.media(post), tapped: 0, place: place)))
    #expect(boxes.hasLent(0, of: place) && !boxes.hasLent(1, of: place))
    // A repost of the same post in the list keeps its own.
    let repost = try HomeMediaViewTests.post("another row", second: 101)
    #expect(!boxes.hasLent(0, of: MediaPlace(row: repost.id, post: post.id)))
    viewer.page(to: 1)
    #expect(!boxes.hasLent(0, of: place) && boxes.hasLent(1, of: place))
    viewer.leave()
    viewer.close()
    #expect(!boxes.hasLent(0, of: place) && !boxes.hasLent(1, of: place))
  }

  /// On mobile data a tap on a video asks for no picture of the post: the one beside it is loaded once it is turned to.
  @Test func aTappedVideoLeavesThePictureBesideItWaiting() async throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    let asked = Mutex<[String]>([])
    display.images = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { (url, _) -> Data? in
      asked.withLock { $0.append(url.absoluteString) }
      return nil
    }
    display.mobileData = true
    let media = MediaViewerTests.media("a.mp4", "b.jpg")
    let picture = media[1].url
    let item = try #require(MediaViewerItem(media: media, tapped: 0))
    let stage = ViewerStageView(item, route: nil) { _ in }
    stage.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    stage.show(item, nil, room: .zero, showsButtons: false)
    stage.layoutIfNeeded()
    for _ in 0..<1_000 { await Task.yield() }
    #expect(asked.withLock { $0 }.isEmpty && display.waitsForTap(picture, .mediaCell))
    stage.show(try #require(item.paged(by: 1)), nil, room: .zero, showsButtons: false)
    await eventually { !asked.withLock { $0 }.isEmpty }
    #expect(Set(asked.withLock { $0 }) == [picture])
  }

  /// The box is found in an indented reply of a post's page, and where the reply is once its row was made anew: while
  /// the viewer is open the conversation can grow.
  @Test func aPictureGoesBackToWhereItsPostIsNow() async throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    (display.images, display.mobileData) = (nil, false)
    let url = HomeMediaViewTests.urls[0]
    let post = try HomeMediaViewTests.post(url, tags: [["imeta", "url \(url)", "dim 200x100"]])
    let item = try #require(
      MediaViewerItem(
        media: HomeMediaViewTests.media(post), tapped: 0, place: MediaPlace(row: post.id, post: post.id)))
    func row(depth: Int) -> some View {
      PostThreadRowView(row: .reply(PostThreadPlace(entry: PostThread.Entry(id: post.id, depth: depth), post: post)))
        .environment(\.dynamicTypeSize, .large)
        .id(depth)
    }
    let host = UIHostingController(rootView: row(depth: 2))
    let window = try HomeLatePictureTests.window(showing: host)
    defer { window.isHidden = true }
    for depth in [2, 1] {
      host.rootView = row(depth: depth)
      window.layoutIfNeeded()
      // Beside the avatar, which stands beside the lines of the replies above it.
      let column = HomeMediaViewTests.column(width: window.bounds.width, size: .large) - CGFloat(depth) * 24
      await eventually { MediaBoxes.shared.box(of: item).map { abs($0.width - column) < 0.5 } == true }
      let box = try #require(MediaBoxes.shared.box(of: item))
      #expect(
        abs(box.maxX - (window.bounds.width - 16)) < 0.5 && abs(box.height - column / 2) < 0.5, "\(depth): \(box)")
    }
  }
}
