import Foundation
import HomeTimeline
import NostrKit
import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Where a profile's banner and avatar stand (docs/spec.md, "Profile") as its list scrolls, on an iPhone 17.
@MainActor @Suite(.serialized)
struct ProfileTopTests {
  /// The header's row scrolled `up` from where it rests, under the bar; less than zero: pulled down.
  static func places(up: CGFloat, reducesMotion: Bool = false) -> ProfileTopPlaces {
    ProfileTopPlaces(
      header: 116 - up, width: 400, bar: 116, barMiddle: 84, side: ProfileTopPlaces.side(.large),
      reducesMotion: reducesMotion)
  }

  @Test func theAvatarGoesUpWithTheHeaderIntoTheMiddleOfTheBarAndStaysThere() {
    let rest = Self.places(up: 0).avatar
    #expect(rest == .init(centre: CGPoint(x: 52, y: 196), side: 72))
    var last = rest
    for up in stride(from: 1, through: 112, by: 1) as StrideThrough<CGFloat> {
      let avatar = Self.places(up: up).avatar
      #expect(avatar.centre.y == rest.centre.y - up, "it left the header's row at \(up)")
      #expect(avatar.centre.x > last.centre.x && avatar.side < last.side)
      last = avatar
    }
    #expect(last == .init(centre: CGPoint(x: 200, y: 84), side: 32))
    #expect(Self.places(up: 5_000).avatar == last)
  }

  @Test func theBannerReachesTheTopOfTheScreenAndAPullStretchesIt() {
    #expect(Self.places(up: 0).banner == CGRect(x: 0, y: 0, width: 400, height: 196))
    #expect(Self.places(up: -90).banner == CGRect(x: 0, y: 0, width: 400, height: 286))
    #expect(Self.places(up: -90).avatar == .init(centre: CGPoint(x: 52, y: 286), side: 72))
    #expect(Self.places(up: 50).banner == CGRect(x: 0, y: -50, width: 400, height: 196))
  }

  /// The bar covers the rows as in every other list, once they are under it, and not the banner before them.
  @Test func theBannerHasNearlyFadedWhenTheBarCoversTheRows() {
    for up in [-90, 0, 79, 80, 5_000] as [CGFloat] {
      let places = Self.places(up: up)
      #expect(places.rowsAreUnderBar == (up >= 80))
      #expect(up <= 0 ? places.bannerOpacity == 1 : places.bannerOpacity < 0.2)
    }
  }

  /// Nothing flies: the large one goes with the row, and the small one comes when it is gone.
  @Test func withReduceMotionTheAvatarFadesInInTheBar() {
    for up in stride(from: 0, through: 300, by: 1) as StrideThrough<CGFloat> {
      let avatar = Self.places(up: up, reducesMotion: true).avatar
      let isLarge = avatar == .init(centre: CGPoint(x: 52, y: 196 - up), side: 72, opacity: avatar.opacity)
      let isSmall = avatar == .init(centre: CGPoint(x: 200, y: 84), side: 32, opacity: avatar.opacity)
      #expect(isLarge != isSmall, "at \(up): \(avatar)")
      #expect((0...1).contains(avatar.opacity))
      if up == 0 { #expect(isLarge && avatar.opacity == 1) }
      if up == 116 { #expect(avatar.opacity == 0) }
      if up == 300 { #expect(isSmall && avatar.opacity == 1) }
    }
  }

  /// In every frame of a scroll, and in the one in which the open bio above the posts is closed, both stand where the
  /// header's row is. The other tab's list, which opens with the header where it was, shows them at the same place.
  @Test func bothTabsShowThemWhereTheHeaderIsInEveryFrame() throws {
    let header = ProfileListState.headerRowID
    let author = HomeFixtures.key(1)
    func list(_ tab: ProfileListTab) throws -> HomeTimelineSource {
      let source = HomeTimelineSource(profile: ProfileHeader(author: author), tab: tab)
      source.start((0..<30).map { HomeFixtures.event(author, 1_000 - 10 * Int64($0)) }, cut: false)
      let bio = (0..<30).map { "Line \($0) of a bio" }.joined(separator: "\n")
      let profile = try JSONSerialization.data(withJSONObject: ["about": bio])
      source.receive([HomeFixtures.event(author, 50, kind: 0, content: String(bytes: profile, encoding: .utf8) ?? "")])
      return source
    }
    func shown(_ sim: ContainerSimulation) throws -> ProfileTopPlaces {
      let places = try #require(sim.controller.profileTop?.places)
      let offset = try #require(sim.offset(of: header))
      #expect(abs(places.header - places.bar - offset) < 0.001, "\(places) at \(offset)")
      return places
    }
    let posts = ContainerSimulation(home: try list(.posts))
    defer { posts.tearDown() }
    posts.beginSetup("scroll")
    posts.idle(2)
    _ = try shown(posts)
    for _ in 0..<4 {
      posts.step(scroll: 15)
      _ = try shown(posts)
    }
    let left = try shown(posts)
    let offset = try #require(posts.offset(of: header))

    let other = try list(.replies)
    other.requestRestore(TimelineAnchor(rowID: header, offset: offset), holdsPosition: false)
    let replies = ContainerSimulation(home: other)
    defer { replies.tearDown() }
    replies.beginSetup("the other tab")
    replies.step()
    #expect(try shown(replies) == left)

    // The first post is the one being read, and the bio above it opens and closes.
    replies.idle(1)
    let height = try #require(replies.controller.indexByID[header].map { replies.controller.layout.heights[$0] })
    for _ in 0..<10 { replies.step(scroll: height * 0.07) }
    for open in [true, false] {
      replies.step { other.setBioOpen(open) }
      _ = try shown(replies)
      replies.step()
      _ = try shown(replies)
    }
  }
}
