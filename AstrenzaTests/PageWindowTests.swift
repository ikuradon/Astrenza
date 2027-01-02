import AstrenzaDesign
import Foundation
import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// The window of a web page over the app, and how the page goes (docs/spec.md, "Links"). No network: its host has no
/// address.
@MainActor @Suite(.hangCap)
struct PageWindowTests {
  /// The page has the look chosen in the app, not the phone's. VoiceOver's scrub closes it, and what was being written
  /// goes on.
  @Test func aPageLooksAsTheAppDoesAndGivesTheKeyboardBack() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let app = UIWindow(windowScene: scene)
    defer { app.isHidden = true }
    let (screen, field) = (UIViewController(), UITextField())
    screen.view.addSubview(field)
    app.rootViewController = screen
    app.overrideUserInterfaceStyle = .dark
    app.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
    app.traitOverrides.accent = .cherry
    app.makeKeyAndVisible()
    #expect(field.becomeFirstResponder())

    let page = try await open(try #require(URL(string: "https://news.example.com/")), over: app)
    let window = try #require(PageWindow.shown)
    #expect(page.traitCollection.userInterfaceStyle == .dark)
    #expect(page.traitCollection.preferredContentSizeCategory == .accessibilityLarge)
    #expect(page.traitCollection.accent == .cherry)
    #expect(window.isKeyWindow)

    #expect(window.accessibilityPerformEscape())
    await eventually { PageWindow.shown == nil }
    #expect(app.isKeyWindow && field.isFirstResponder && window.isHidden)
  }

  /// As iOS asks it to go for its button, it goes back into the card it was opened from. Until it is there its window
  /// takes the taps, and a second one on the button changes nothing.
  @Test func aPageGoesBackIntoItsCard() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let app = UIWindow(windowScene: scene)
    defer { app.isHidden = true }
    let address = "https://news.example.com/"
    // The first is in a post that is scrolled away.
    let cards = ZStack(alignment: .topLeading) {
      ForEach([-400.0, 500], id: \.self) { y in
        Color.gray.pressed(.link(address)).frame(width: 300, height: 80).offset(x: 40, y: y)
      }
    }
    app.rootViewController = UIHostingController(
      rootView: cards.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).ignoresSafeArea())
    app.makeKeyAndVisible()
    app.layoutIfNeeded()
    let link = try #require(URL(string: address))
    let card = CGRect(x: 40, y: 500, width: 300, height: 80)
    #expect(PressAnchorView.frame(ofLink: link, in: app) == card)

    let page = try await open(link, over: app)
    let window = try #require(PageWindow.shown)
    page.dismiss(animated: true)
    let mask = try #require(page.view.mask)
    let end = page.view.convert(mask.frame, to: nil)
    for side in [end.minX - card.minX, end.minY - card.minY, end.width - 300, end.height - 80] {
      #expect(abs(side) < 0.5, "\(end)")
    }
    let button = window.hitTest(CGPoint(x: 30, y: 80), with: nil)
    #expect(button != nil && button?.isDescendant(of: page.view) == false)
    page.dismiss(animated: true)
    window.close()
    #expect(page.presentingViewController != nil && PageWindow.shown === window)
    await eventually { PageWindow.shown == nil }
    #expect(app.isKeyWindow)
  }

  /// When a notification is tapped the page is closed, also with iOS's share sheet open over it.
  @Test func aPageClosesWithWhatIsOpenOverIt() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let app = UIWindow(windowScene: scene)
    defer { app.isHidden = true }
    app.rootViewController = UIViewController()
    app.makeKeyAndVisible()
    let page = try await open(try #require(URL(string: "https://news.example.com/")), over: app)
    let sheet = UIViewController()
    page.present(sheet, animated: false)
    await eventually { sheet.viewIfLoaded?.window != nil && !sheet.isBeingPresented }
    WebLinks.closePage()
    await eventually { PageWindow.shown == nil }
  }

  /// Without its card in sight the page gets a little smaller. With Reduce Motion nothing moves.
  @Test func aPageFadesWithoutItsCardAndWithReduceMotion() {
    func size(flyingTo card: CGRect?, isStill: Bool) -> CGSize {
      let page = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
      PageFlight.fly(page, to: card, isStill: isStill) {}
      #expect(page.alpha == 0 && page.mask == nil)
      return page.frame.size
    }
    #expect(size(flyingTo: nil, isStill: false) == CGSize(width: 360, height: 720))
    for card in [nil, CGRect(x: 40, y: 500, width: 300, height: 80)] {
      #expect(size(flyingTo: card, isStill: true) == CGSize(width: 400, height: 800))
    }
  }

  private func open(_ url: URL, over app: UIWindow) async throws -> UIViewController {
    PageWindow.show(url, over: app)
    let ground = try #require(PageWindow.shown?.rootViewController)
    await eventually { ground.presentedViewController?.isBeingPresented == false }
    return try #require(ground.presentedViewController)
  }
}
