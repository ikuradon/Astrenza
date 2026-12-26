import HomeTimeline
import Pictures
import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// A picture of a draft in the app's one viewer (docs/spec.md, "Pictures in a post").
@MainActor @Suite(.hangCap)
struct ComposerViewerTests {
  /// All of the post's, as they lie with the draft. None has an address: there is nothing a server could be asked for.
  @Test func theViewerShowsTheDraftsOwnPicturesAndKnowsNoAddress() async throws {
    let composer = ComposerPicturesTests()
    let model = await composer.open(try await composer.writer())
    await model.addPictures(ComposerPicturesTests.picks(1, 2))
    let pictures = model.pictures.items
    model.pictures.describe(pictures[0], "Hills")
    let item = try #require(await model.pictures.viewed(pictures[1]))
    #expect(item.index == 1 && item.media.map(\.url) == ["", ""] && item.media.map(\.alt) == ["Hills", nil])

    let stage = ViewerStageView(item, route: nil) { _ in }
    stage.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    for shown in [item, try #require(item.paged(by: -1))] {
      stage.show(shown, nil, room: .zero, showsButtons: false)
      stage.layoutIfNeeded()
      let page = try #require(stage.page)
      #expect(page.media == shown.shown && page.picture?.zoom.isHidden == false)
    }
  }

  /// The sheet can go with the viewer open. The lists under it stay, and take the tap on the status bar again.
  @Test func theListsTakeTheirTapAgainWhenTheViewersScreenIsGone() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    defer { window.isHidden = true }
    let host = UIHostingController(rootView: AnyView(CoveredLists(areCovered: false)))
    window.rootViewController = host
    window.isHidden = false
    let list = UIScrollView()
    window.addSubview(list)
    host.view.layoutIfNeeded()
    host.rootView = AnyView(CoveredLists(areCovered: true))
    await eventually { !list.scrollsToTop }
    host.rootView = AnyView(EmptyView())
    await eventually { list.scrollsToTop }
  }
}
