import NostrKit
import Testing
import UIKit

@testable import Astrenza

/// The pictures in the accounts' menu: a menu that changes while it is open loses the tap on it.
@MainActor @Suite(.hangCap)
struct AccountMenuPicturesTests {
  private func entry(_ number: Int) -> AccountListEntry { AccountListEntry(account: HomeFixtures.key(number)) }

  @Test func aPictureIsDrawnOnceAndNoneWhileTheMenuMayBeOpen() async throws {
    let (menu, pictures) = (AccountMenuPictures(open: .milliseconds(300)), AccountPictures())
    await menu.draw([entry(1)], from: pictures, scale: 1)
    let first = try #require(menu.images[entry(1).account])
    await menu.draw([entry(1)], from: pictures, scale: 1)
    #expect(menu.images[entry(1).account] === first)

    menu.menuOpens()
    let drawing = Task { await menu.draw([entry(1), entry(2)], from: pictures, scale: 1) }
    for _ in 0..<20 { await Task.yield() }
    #expect(menu.images.count == 1)
    await drawing.value
    #expect(menu.images.count == 2 && menu.images[entry(1).account] === first)
  }
}
