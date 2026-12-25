import HTTPFetch
import HomeTimeline
import ResolverCore
import Resolvers
import Testing
import UIKit

@testable import Astrenza

/// The full-screen viewer's pages in a window (docs/spec.md, "A post in a list").
@MainActor
@Suite(.serialized)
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
}
