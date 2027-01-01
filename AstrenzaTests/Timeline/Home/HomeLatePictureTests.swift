import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// What a row shows of a picture before it is there, and that one that loads later shows without the row being made
/// again.
@MainActor @Suite(.serialized)
struct HomeLatePictureTests {
  static let author = HomeFixtures.key(1)
  static let avatar = "https://media.example.com/avatar.jpg"

  @Test func anAvatarLoadedLateShowsInTheRowOnScreen() throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    let cache = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    (display.images, display.mobileData) = (cache, false)

    var home = HomeMaterializer(authors: [Self.author])
    let note = HomeFixtures.event(Self.author, 100, content: "a note")
    let profile = HomeFixtures.event(
      Self.author, 50, kind: 0, content: "{\"name\":\"alice\",\"picture\":\"\(Self.avatar)\"}")
    _ = home.start([note, profile], cut: false)

    let host = UIHostingController(rootView: HomePostRowContent(post: try #require(home.post(note.id))))
    let window = try Self.window(showing: host)
    defer { window.isHidden = true }
    #expect(!Self.showsThePicture(window))

    cache.keep(HomeResolverLayoutTests.picture(width: 240, height: 240), for: Self.avatar, .avatar)
    #expect(home.apply([.image(Self.avatar, .avatar)]) == [note.id])
    host.rootView = HomePostRowContent(post: try #require(home.post(note.id)))
    #expect(Self.showsThePicture(window))
  }

  /// A picture that is not there: its box shows the blurhash the post names, here of one colour, and a content warning's
  /// cover shows nothing of it.
  @Test(arguments: [false, true])
  func aBlurhashShowsInTheBoxButNotUnderACover(covered: Bool) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    (display.images, display.mobileData) = (nil, false)
    let url = "https://media.example.com/a.jpg"
    var home = HomeMaterializer(authors: [Self.author])
    let note = HomeFixtures.event(
      Self.author, 100,
      tags: [["imeta", "url \(url)", "dim 400x300", "blurhash 00NYjj"]] + (covered ? [["content-warning"]] : []),
      content: url)
    _ = home.start([note], cut: false)
    let row = HomePostRowContent(post: try #require(home.post(note.id)))
    let window = try Self.window(showing: UIHostingController(rootView: row))
    defer { window.isHidden = true }
    #expect(Self.showsThePicture(window) == !covered)
  }

  static func window(showing host: UIViewController) throws -> UIWindow {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 370, height: 300)
    window.rootViewController = host
    window.isHidden = false
    return window
  }

  /// What `window` draws, a pixel for each point: red, green, blue and alpha, from the top left.
  static func pixels(of window: UIWindow) -> [UInt8]? {
    window.layoutIfNeeded()
    let (width, height) = (Int(window.bounds.width), Int(window.bounds.height))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let drawn = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
      window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let image = drawn.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return pixels
  }

  /// Whether enough of what `window` draws has the colour of `HomeResolverLayoutTests.picture`.
  static func showsThePicture(_ window: UIWindow) -> Bool {
    guard let pixels = Self.pixels(of: window) else { return false }
    let colour: [Int] = [204, 77, 51]
    var matching = 0
    for index in stride(from: 0, to: pixels.count, by: 4) {
      let isThePicture = (0..<3).allSatisfy { channel in
        let difference: Int = Int(pixels[index + channel]) - colour[channel]
        return abs(difference) < 12
      }
      if isThePicture { matching += 1 }
    }
    return matching > 400
  }
}
