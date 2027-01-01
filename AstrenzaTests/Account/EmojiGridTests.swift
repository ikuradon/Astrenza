import HomeTimeline
import NostrKit
import NostrTestSupport
import SwiftUI
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The list of emoji in a window: the index leads to the very place, however much stands before it, and what is looked at
/// stays when a set comes.
@MainActor @Suite(.hangCap)
struct EmojiGridTests {
  private static let me = TestSigner(label: "emoji-grid")
  private static let maker = TestSigner(label: "emoji-grid-maker")

  private static func set(_ number: Int) -> Event {
    let emoji = (0..<95).map {
      ["emoji", "e\(number)_\($0)", "https://example.com/\(number)/\($0).png"] as NostrKit.Tag
    }
    return maker.sign(createdAt: 100, kind: EmojiLists.setKind, tags: [["d", "\(number)"]] + emoji, content: "")
  }

  private static func list(of sets: [Event], at time: Int64) -> Event {
    me.sign(
      createdAt: time, kind: EmojiLists.listKind, tags: sets.map { ["a", "\(EmojiLists.address(of: $0))"] }, content: ""
    )
  }

  @Test func theIndexLeadsToThePlaceAndASetMovesNothing() async throws {
    let sets = (0..<30).map(Self.set)
    let store = FixtureEventStore([Self.list(of: sets, at: 100)] + sets)
    let backend = FakeBackend()
    backend.timelineStore = store
    let activity = OwnActivityModel(account: Self.me.publicKey)
    let writer = AccountWriter(account: Self.me.publicKey, activity: activity, backend: backend)
    let model = EmojiBoardModel()
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(
      rootView: EmojiGrid(model: model, emoji: writer.emoji, activity: activity) { _ in })
    window.isHidden = false
    defer { window.isHidden = true }
    await eventually { model.index.count == 40 && model.board.firstRow(of: "flags") != nil }
    let scroll = try #require(Self.scrollView(in: window))
    func row() -> CGFloat { (scroll.contentOffset.y + scroll.adjustedContentInset.top) / model.rowHeight }

    for entry in model.index.reversed() {
      let first = CGFloat(model.board.firstRow(of: entry.id) ?? 0)
      model.jump(to: entry.id)
      await eventually { row() == first }
      #expect(model.current == entry.id)
    }
    #expect(model.crossing?.id == "smileys")
    model.jump(to: "flags")
    #expect(model.crossing?.id == model.index[1].id)
    let flags = try #require(model.board.firstRow(of: "flags"))
    await eventually { row() == CGFloat(flags) }

    // While the list moves nothing comes in above it.
    model.moves(true)
    let new = Self.set(30)
    store.add([new, Self.list(of: [new] + sets, at: 200)])
    await writer.emoji.readLists()
    await eventually { writer.emoji.lists.setCount == 31 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.board.firstRow(of: "flags") == flags)
    model.moves(false)
    let now = try #require(model.board.firstRow(of: "flags"))
    #expect(now == flags + 1 + (95 + model.board.columns - 1) / model.board.columns)
    await eventually { row() == CGFloat(now) }
    #expect(model.current == "flags")
  }

  /// At the top a set that comes moves what is under it down: a tap that was on its way would pick what stands there now.
  @Test func aTapPicksNothingRightAfterASetMovedTheRows() async throws {
    let sets = (0..<3).map(Self.set)
    func lists(_ sets: [Event]) -> EmojiLists { EmojiLists(list: Self.list(of: sets, at: 1), sets: sets) }
    let model = EmojiBoardModel()
    model.fit(into: 380, .large)
    model.show(lists([sets[0]]))
    await model.readUnicode()
    model.jump(to: "flags")
    let flags = try #require(model.board.firstRow(of: "flags"))
    model.show(lists([sets[1], sets[0]]))
    #expect(model.board.firstRow(of: "flags") != flags)
    #expect(model.takesTaps(), "what is looked at stayed where it was")

    model.jump(to: "top")
    model.show(lists([sets[2], sets[1], sets[0]]))
    #expect(!model.takesTaps() && model.takesTaps(at: .now + .seconds(1)))
  }

  private static func scrollView(in view: UIView) -> UIScrollView? {
    (view as? UIScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
  }
}
