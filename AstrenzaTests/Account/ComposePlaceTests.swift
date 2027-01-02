import CoreGraphics
import Foundation
import NostrKit
import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// Where the button for a new post stands (docs/spec.md, "The compose button").
@MainActor @Suite(.serialized, .hangCap)
struct ComposePlaceTests {
  /// The room between the bars: a large phone, the smallest, one on its side, and bars that left almost nothing.
  nonisolated static let pages = [
    CGSize(width: 440, height: 790), CGSize(width: 375, height: 530), CGSize(width: 740, height: 260),
    CGSize(width: 375, height: 60),
  ]

  /// Chosen once, it is at the same share of every screen: over neither bar nor in the middle.
  @Test(arguments: pages)
  func itIsNeverUnderABar(page: CGSize) {
    for edge in [ComposeSpot.Edge.left, .right] {
      for height in [0, 0.37, 1] {
        let spot = ComposeSpot(edge: edge, height: height)
        let frame = spot.frame(in: page)
        #expect(frame.minY >= 0 && (frame.maxY <= page.height || page.height < 72), "\(frame)")
        #expect(edge == .left ? frame.maxX < page.width / 2 : frame.minX > page.width / 2)
        // Let go of where it is, it stays there.
        guard page.height > 100 else { continue }
        let same = ComposeSpot(nearest: CGPoint(x: frame.midX, y: frame.midY), in: page)
        #expect(same.edge == edge && abs(same.height - height) < 0.001)
      }
    }
  }

  /// The unread pill has the top right corner of a list, and a tap there goes to the newest post.
  @Test func atTheTopItLeavesThePillItsPlace() {
    let page = CGSize(width: 400, height: 700)
    for text in DynamicTypeSize.allCases {
      let pill = TimelineUnreadPill(unread: 1_234, hidden: false) {}.dynamicTypeSize(text)
      let height = UIHostingController(rootView: pill).sizeThatFits(in: page).height
      for edge in [ComposeSpot.Edge.left, .right] {
        let top = ComposeSpot(edge: edge, height: 0).frame(in: page, text: text).minY
        #expect(top >= height && top < height + 4, "\(text): \(top) and \(height)")
      }
    }
  }

  @Test func letGoOfItGoesToTheNearerEdgeAtThatHeight() {
    let page = CGSize(width: 400, height: 700)
    let left = ComposeSpot(nearest: CGPoint(x: 190, y: 300), in: page)
    #expect(left.edge == .left && left.frame(in: page).midY == 300)
    // Beyond a bar, and a number that is none.
    #expect(ComposeSpot(nearest: CGPoint(x: 210, y: -40), in: page) == ComposeSpot(edge: .right, height: 0))
    #expect(ComposeSpot(height: .nan) == ComposeSpot())
  }

  /// A banner has the whole width, and only where the button is as low as it does it stay on the free side.
  @Test func aBannerMakesRoomForTheButtonOnEitherSide() {
    let page = CGSize(width: 400, height: 700)
    // Narrower, its words need more lines.
    let height: (CGFloat) -> CGFloat = { $0 < 350 ? 90 : 60 }
    for edge in [ComposeSpot.Edge.left, .right] {
      for share in stride(from: 0.0, through: 1, by: 0.05) {
        let button = ComposeSpot(edge: edge, height: share).frame(in: page)
        let banner = BesideButton.banner(beside: button, in: page, height: height)
        #expect(!banner.intersects(button) && banner.maxY < page.height)
        #expect(banner.width == (share < 0.8 ? 376 : banner.width))
      }
      let low = BesideButton.banner(beside: ComposeSpot(edge: edge).frame(in: page), in: page, height: height)
      #expect(low.width < 320 && low.height == 90 && (edge == .left ? low.maxX == 388 : low.minX == 12))
    }
  }

  /// In the bar it takes the place of one tab. The order the user gave the others holds.
  @Test func theBarHasFivePlacesInTheUsersOrder() {
    let order: [ComposePlace.Tab] = [.profile, .home, .mentions, .messages, .search]
    var place = ComposePlace()
    #expect(TabOrder.bar(order, place) == order.map(BarPlace.tab))
    place.isInBar = true
    let others: [BarPlace] = [.tab(.home), .tab(.mentions), .tab(.messages), .tab(.search)]
    #expect(TabOrder.bar(order, place) == Array(others[..<2]) + [.compose] + others[2...])
    place.slot = .left
    #expect(TabOrder.bar(order, place) == [.compose] + others)
    (place.slot, place.replaced) = (.right, .messages)
    #expect(TabOrder.bar(order, place) == [.tab(.profile), .tab(.home), .tab(.mentions), .tab(.search), .compose])
  }

  /// What leads to a tab leads there without its place in the bar too: the menu of the account's picture, a
  /// notification, and what the tab opens itself.
  @Test func aTabThatMadeRoomIsReachedOverHome() async throws {
    let backend = FakeBackend()
    backend.currentAccount = FixtureData.account
    let app = AppModel(backend: backend)
    defer { AppPreferences.shared = AppPreferences(store: MemoryPreferences()) }
    await app.launch()
    let tabs = try #require(app.tabs)
    (app.preferences.composePlace.isInBar, app.preferences.composePlace.replaced) = (true, .mentions)
    tabs.barChanged()
    let post = HomeFixtures.event(FixtureData.account, 100, content: "a post").id
    let notification = AlertCard.Target(account: FixtureData.account, post: post)
    tabs.selection = .search

    await app.open(notification)
    #expect(tabs.selection == .home && tabs.homePath.map(\.target) == [.tab(.mentions), .post(.id(post))])
    #expect(tabs.isCovered(.mentions) && tabs.mentionsPath.isEmpty)
    // One without a post: the list itself.
    await app.open(AlertCard.Target(account: FixtureData.account))
    #expect(tabs.homePath.map(\.target) == [.tab(.mentions)] && !tabs.isCovered(.mentions))
    // Once, however often it is asked for.
    tabs.show(.mentions)
    #expect(tabs.homePath.count == 1)
    await app.open(AlertCard.Target(account: FixtureData.account, tab: .messages))
    #expect(tabs.selection == .messages && tabs.homePath.count == 1)

    // Another tab makes room, the one that is shown: nobody stays where there is no tab, and Mentions is in the bar
    // again.
    app.preferences.composePlace.replaced = .messages
    tabs.barChanged()
    #expect(tabs.selection == .home && tabs.homePath.isEmpty)
    tabs.show(.messages)
    tabs.openMessageRequests()
    #expect(tabs.homePath.map(\.target) == [.tab(.messages), .messageRequests])
    await tabs.session.stop()
  }
}
