import AstrenzaDesign
import HomeTimeline
import Resolvers
import SwiftUI
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The accent colour and the outline of avatars (docs/spec.md, "Display").
@MainActor @Suite(.serialized, .hangCap)
struct AppLookTests {
  /// Another accent reaches what is on the screen already, without a view made anew: what UIKit tints, and a colour a
  /// SwiftUI view asked for.
  @Test func anotherAccentReachesWhatShowsAlready() throws {
    let preferences = AppPreferences(store: MemoryPreferences())
    let host = UIHostingController(rootView: Rectangle().fill(.tint).ignoresSafeArea())
    let window = try HomeLatePictureTests.window(showing: host)
    defer { window.isHidden = true }
    window.overrideUserInterfaceStyle = .light
    for accent in [Accent.violet, .cherry, .forest] {
      preferences.accent = accent
      AppLook(preferences).set(on: window)
      window.updateTraitsIfNeeded()
      let words = UIColor(accent.words.color).resolvedColor(with: host.traitCollection)
      #expect(host.view.tintColor.resolvedColor(with: host.traitCollection) == words)
      let pixels = try #require(HomeLatePictureTests.pixels(of: window))
      let drawn = Int(pixels[0]) << 16 | Int(pixels[1]) << 8 | Int(pixels[2])
      #expect(drawn == Int(accent.words.light), "\(accent): \(String(drawn, radix: 16))")
    }
  }

  /// An avatar fills its square or not, by the outline chosen, in a row and where a planet stands for the picture.
  @Test(arguments: AvatarForm.allCases)
  func everyAvatarHasTheOutlineChosen(_ form: AvatarForm) async throws {
    AppPreferences.shared = AppPreferences(store: MemoryPreferences())
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    AppPreferences.shared.avatars = form
    let person = HomeFixtures.key(3)
    #expect(await ImageCache.app.drawPlanet(of: person) != nil)
    let avatar = HomeAvatarCircle(
      author: person, profile: HomeProfile(name: "Example", picture: nil), picturesReady: 0, size: 40)
    let row = HomePostRowContent(post: try #require(HomePost(event: HomeFixtures.event(person, 100, content: "hello"))))
    for view in [AnyView(avatar), AnyView(row.frame(width: 320))] {
      let corner = try Self.corner(view)
      #expect(abs(corner.side - 40) <= 1, "\(form): \(corner.side)")
      // How far from the corner, on the line from there to the middle, the picture begins.
      let expected = form.corner(of: 40) * (1 - 0.5.squareRoot())
      #expect(abs(Double(corner.begins) - expected) <= 1, "\(form): \(corner.begins), not \(expected)")
    }
  }

  /// A sample of a post and the preview of one have no account that could act: the signs under it look as in a list.
  @Test func theSignsUnderASampleLookAsInAList() throws {
    let (account, backend) = (HomeFixtures.key(1), FakeBackend())
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    let event = HomeFixtures.event(HomeFixtures.key(3), 100, content: "hello")
    let bar = HomeActionBar(post: try #require(HomePost(event: event))).frame(width: 320)
    let drawn = try [nil, writer].map { writer in
      let host = UIHostingController(rootView: bar.environment(\.accountWriter, writer))
      let window = try HomeLatePictureTests.window(showing: host)
      defer { window.isHidden = true }
      window.overrideUserInterfaceStyle = .light
      return try #require(HomeLatePictureTests.pixels(of: window))
    }
    #expect(drawn[0].contains { $0 < 200 } && drawn[0] == drawn[1])
  }

  /// How high the first thing at the left edge of `view` is, and where its diagonal begins, in points.
  private static func corner(_ view: some View) throws -> (side: Int, begins: Int) {
    let window = try HomeLatePictureTests.window(
      showing: UIHostingController(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity)))
    defer { window.isHidden = true }
    window.overrideUserInterfaceStyle = .light
    let pixels = try #require(HomeLatePictureTests.pixels(of: window))
    let (width, height) = (Int(window.bounds.width), Int(window.bounds.height))
    // On white. What is there by half counts.
    let isDrawn = { (x: Int, y: Int) in pixels[(y * width + x) * 4..<(y * width + x) * 4 + 3].contains { $0 < 200 } }
    // Through its middle: the round one touches the edge there alone.
    let left = try #require((0..<width).first { x in (0..<height).contains { isDrawn(x, $0) } })
    let rows = (0..<height).filter { isDrawn(left + 20, $0) }
    let top = try #require(rows.first)
    let side = try #require(rows.last) - top + 1
    return (side, try #require((0..<side).first { isDrawn(left + $0, top + $0) }))
  }
}
