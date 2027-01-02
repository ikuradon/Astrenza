import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import SwiftUI
import Sync
import Testing
import TimelineRows
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// What the buttons under a post tell where there are none (docs/spec.md, "A post in a list").
@MainActor
struct PostSignsTests {
  private static let me = HomeFixtures.key(9)
  private static let relay = RelayURL("wss://relay.example.com")

  private static func outbox(_ event: Event, _ progress: [OutboxRelay]) -> [EventID: OutboxItem] {
    [event.id: OutboxItem(OutboxEntry(event: event, createdAt: 1, relays: progress, isPlanned: true))]
  }

  /// Each of them comes late, to a post that is on the screen: it shows, and no row gets another height by it. Nor is it
  /// needed where the buttons tell the same.
  @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility5])
  func aSignShowsAndKeepsTheRowsHeight(size: DynamicTypeSize) throws {
    let event = HomeFixtures.event(Self.me, 100)
    var post = try #require(HomePost(event: event))
    post.profile = HomeProfile(name: "Somebody with quite a long name", picture: nil)
    let states: KeyValuePairs<String, (AccountWriter) -> Void> = [
      "nothing": { _ in },
      "liked": { $0.activity.expect(.reaction(.heart), true, on: event.id) },
      "reposted": { $0.activity.expect(.repost, true, on: event.id) },
      "on its way": { $0.follow(Self.outbox(event, [OutboxRelay(relay: Self.relay)])) },
      "not sent": {
        $0.follow(Self.outbox(event, [OutboxRelay(relay: Self.relay, progress: .refused, reason: "no")]))
      },
    ]
    var (heights, pictures) = (Set<CGFloat>(), Set<Data>())
    for (name, happens) in states {
      let writer = AccountWriter(
        account: Self.me, activity: OwnActivityModel(account: Self.me), backend: FakeBackend())
      happens(writer)
      let row = CollectionRowContent(
        row: TimelineRowModel(id: TimelineRowID("row"), content: .post(post)), dynamicTypeSize: size,
        look: RowLook(buttons: .hidden), activation: .none, writer: writer)
      let room = CGSize(width: 375, height: CGFloat.greatestFiniteMagnitude)
      heights.insert(UIHostingController(rootView: row).sizeThatFits(in: room).height)
      #expect(heights.count == 1, "\(name): \(heights)")
      let signs = PostSigns(post: post)
        .environment(\.accountWriter, writer).environment(\.rowLook, RowLook(buttons: .hidden))
        .dynamicTypeSize(size).frame(width: 200, height: 40)
      pictures.insert(try #require(ImageRenderer(content: signs).uiImage?.pngData()))
    }
    // "Not sent" is drawn by the button over its place.
    #expect(pictures.count == states.count - 1)
  }
}
