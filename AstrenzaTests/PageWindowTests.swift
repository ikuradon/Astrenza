import AstrenzaDesign
import Foundation
import Testing
import UIKit

@testable import Astrenza

/// The window of a web page over the app (docs/spec.md, "Links"). No network: its host has no address.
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

    PageWindow.show(try #require(URL(string: "https://news.example.com/")), over: app)
    let window = try #require(PageWindow.shown)
    await eventually { window.rootViewController?.presentedViewController?.isBeingPresented == false }
    let page = try #require(window.rootViewController?.presentedViewController)
    #expect(page.traitCollection.userInterfaceStyle == .dark)
    #expect(page.traitCollection.preferredContentSizeCategory == .accessibilityLarge)
    #expect(page.traitCollection.accent == .cherry)
    #expect(window.isKeyWindow)

    #expect(window.accessibilityPerformEscape())
    await eventually { PageWindow.shown == nil }
    #expect(app.isKeyWindow && field.isFirstResponder && window.isHidden)
  }
}
