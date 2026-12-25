import HTTPFetch
import HomeTimeline
import ResolverCore
import Resolvers
import SwiftUI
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

  /// The planet turns until the picture is there; a symbol stands for one that does not come.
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
    let page = ViewerPicture(MediaViewerTests.media("late.jpg")[0], route: nil)
    func hasPlanet() -> Bool { page.subviews.contains { $0 is LoadingPlanetView && !$0.isHidden } }
    func hasSymbol() -> Bool { page.subviews.contains { ($0 as? UIImageView)?.image != nil && !$0.isHidden } }
    page.isOnScreen = true
    #expect(hasPlanet() && !hasSymbol())
    open.finish()
    await eventually { !hasPlanet() }
    #expect(hasSymbol())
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
