import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// The pull of a list that SwiftUI draws (docs/spec.md, "A pull"). The view behind such a list is looked for on the
/// screen (`refreshesOnPull`): where it is not found, a finger only stretches the list, and nothing says so.
@MainActor @Suite(.serialized, .hangCap)
struct RefreshesOnPullTests {
  @Test func messagesAndSearchCanBePulled() async throws {
    let world = try MessagesHarness()
    let timelines = TimelinesModel(account: world.session.account, store: world.backend.userTimelines)
    try await becomesAPulledList(MessagesView(model: world.model, openRequests: {}, chooseRelays: {}))
    try await becomesAPulledList(SearchView(model: SearchModel(session: world.session), timelines: timelines))
  }

  private func becomesAPulledList(_ screen: some View) async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: NavigationStack { screen })
    window.isHidden = false
    defer { window.isHidden = true }
    let latest = ContinuousClock.now + .seconds(10)
    while !Self.hasAPulledList(window), .now < latest { try await Task.sleep(for: .milliseconds(20)) }
    #expect(Self.hasAPulledList(window), "\(type(of: screen))")
  }

  private static func hasAPulledList(_ view: UIView) -> Bool {
    if view is UICollectionView, view.subviews.contains(where: { $0 is PullView }) { return true }
    return view.subviews.contains(where: hasAPulledList)
  }
}
