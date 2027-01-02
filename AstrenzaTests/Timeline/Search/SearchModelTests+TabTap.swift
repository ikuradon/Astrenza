import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// A tap on the Search tab while it is shown (docs/spec.md, "Tabs").
extension SearchModelTests {
  /// What other words find shows from its top. Nobody was further down in it, so a tap there leads nowhere.
  @Test func theWayBackEndsWithOtherWords() async throws {
    let lines = String(repeating: "\nsynthetic", count: 6)
    let notes = (0..<20).map { note(Int64(100 - $0), "walk\($0 < 15 ? " home" : "")" + lines) }
    let run = try await running(notes)
    defer { run.task.cancel() }
    let (model, taps) = (run.model, TabTaps())
    model.text = "home"
    await eventually { model.source.stored.count == 15 }
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let timelines = TimelinesModel(account: alice.publicKey, store: MemoryUserTimelines())
    window.rootViewController = UIHostingController(
      rootView: SearchView(model: model, timelines: timelines, taps: taps))
    window.isHidden = false
    defer { window.isHidden = true }
    // Found, it has the control that keeps a sheet where it is.
    await eventually { (taps.list as? UIView)?.listAround()?.refreshControl != nil }
    let list = try #require((taps.list as? UIView)?.listAround())
    func rows() -> Int { (0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) } }
    func down() -> CGFloat { list.contentOffset.y + list.adjustedContentInset.top }
    await eventually { rows() > 15 && list.contentSize.height > list.bounds.height + 600 }

    let before = rows()
    list.contentOffset.y += 600
    taps.list?.tabTapped()
    await eventually { down() <= 1 && !list.isScrollAnimating }
    model.text = "walk"
    await eventually { rows() >= before + 5 }
    taps.list?.tabTapped()
    for _ in 0..<5 { await Task.yield() }
    #expect(!list.isScrollAnimating && down() <= 1, "down in what was never scrolled through")
  }
}
