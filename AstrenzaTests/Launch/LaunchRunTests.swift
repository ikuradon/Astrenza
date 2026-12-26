import DebugTimelineWorld
import Foundation
import NostrKit
import SwiftUI
import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// What the phone remembers of a start (docs/spec.md, "The start"). One after another: how long each took is told to all.
@MainActor @Suite(.serialized, .hangCap)
struct LaunchRunTests {
  private static let alice = TestSigner(label: "launch-alice")
  private let first = FixtureData.key(211)
  private let second = FixtureData.key(212)

  /// A diary of its own.
  private func diary(_ work: @MainActor (UserDefaults) async throws -> Void) async throws {
    let name = "launch-run-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer {
      defaults.removePersistentDomain(forName: name)
      LaunchClock.told = nil
    }
    try await work(defaults)
  }

  private func moment() throws -> LaunchMoment {
    LaunchMoment(date: try Date("2026-11-20T12:00:00Z", strategy: .iso8601), zone: .gmt)
  }

  private func covered(_ app: AppModel?, by launch: LaunchRun, _ phase: ScenePhase = .active) -> some View {
    Color.clear.modifier(CoveredAtLaunch(app: app, launch: launch)).environment(\.scenePhase, phase)
  }

  private func window(showing content: UIViewController) throws -> UIWindow {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = content
    window.isHidden = false
    return window
  }

  /// The look and the text size chosen in the settings hold from the first drawing on, whatever the phone has.
  @Test(arguments: [Appearance.light, .dark]) func theStartHasTheChosenLookAtOnce(_ appearance: Appearance) throws {
    let preferences = AppPreferences(store: MemoryPreferences())
    (preferences.appearance, preferences.textSize) = (appearance, .xxxLarge)
    let run = LaunchRun(plan: LaunchPlan(show: .start(.light), stands: 0.8, intro: 0.59), moment: nil)
    let window = try window(showing: UIHostingController(rootView: covered(nil, by: run).looks(as: preferences)))
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    let stage = try #require(screens(in: window).first?.stage)
    #expect(stage.colors.isDark == (appearance == .dark))
    #expect(stage.textScale > 1.2)
  }

  private func screens(in view: UIView) -> [LaunchScreenView] {
    view.subviews.flatMap { ($0 as? LaunchScreenView).map { [$0] } ?? screens(in: $0) }
  }

  /// Once, and only when Home was what the user waited for.
  @Test(arguments: [true, false]) func aStartIsWrittenDownWithTheTimeItTook(_ sawHome: Bool) async throws {
    try await diary { defaults in
      LaunchClock.told = 0.31
      let run = LaunchRun(plan: nil, moment: try moment(), defaults: defaults)
      if !sawHome { await run.follow(.wanted) }
      run.homeStands(at: 0)
      await run.follow(.opened(isSettled: true))
      run.homeStands(at: 1)
      let diary = LaunchDiary.stored(in: defaults)
      #expect(diary.starts == (sawHome ? [0.31] : []))
      #expect(diary.day == 20_261_120)
    }
  }

  /// The user tapped the start screen away, or it went by itself after three seconds: the start is as long as it is. But
  /// Home of an account the user changed to meanwhile says nothing about it.
  @Test(arguments: [true, false]) func aStartIsAlsoWrittenDownWhenHomeComesAfterTheCover(_ isItsHome: Bool) async throws
  {
    try await diary { defaults in
      let backend = AccountsBackend(author: Self.alice.publicKey)
      backend.base.timelineStore = RecordingStore([
        Self.alice.sign(createdAt: 100, kind: 1, content: "a synthetic post")
      ])
      backend.base.accounts = [first, second]
      backend.currentAccount = first
      let app = AppModel(backend: backend)
      await app.launch()
      let run = LaunchRun(
        plan: LaunchPlan(show: .start(.light), stands: 0.8, intro: 0.59), moment: try moment(), defaults: defaults)
      let window = try window(showing: UIHostingController(rootView: covered(app, by: run)))
      defer { window.isHidden = true }
      // Time for the view to say whatever it says of a cover that stands, and of one that has gone.
      try await Task.sleep(for: .milliseconds(300))
      run.tap()
      await eventually { run.cover.look == .gone }
      try await Task.sleep(for: .milliseconds(300))
      #expect(LaunchDiary.stored(in: defaults).starts.isEmpty)

      if !isItsHome { await app.switchTo(second) }
      LaunchClock.told = 3.6
      let tabs = try #require(app.tabs)
      tabs.home.appeared()
      let home = HomeRunDriver(tabs: tabs)
      defer { home.stop() }
      await eventually { tabs.home.source != nil }
      let list = TopInView()
      tabs.home.source?.rowPlacement = list
      await eventually { tabs.session.homeFirst.isOver }
      #expect(tabs.session.homeFirst.stood != nil)
      try await Task.sleep(for: .milliseconds(300))
      #expect(LaunchDiary.stored(in: defaults).starts == (isItsHome ? [3.6] : []))
      withExtendedLifetime(list) {}
    }
  }

  /// Whoever used the app a moment ago was not away, whichever window it was in and however it ended.
  @Test func theAppRemembersThatItIsUsed() async throws {
    try await diary { defaults in
      LaunchDiary.change(in: defaults) { $0.left = .distantPast }
      // As a second window has it.
      let run = LaunchRun(plan: nil, moment: nil, defaults: defaults)
      let host = UIHostingController(rootView: covered(nil, by: run, .inactive))
      let window = try window(showing: host)
      defer { window.isHidden = true }
      try await Task.sleep(for: .milliseconds(100))
      #expect(LaunchDiary.stored(in: defaults).left == Date.distantPast)
      host.rootView = covered(nil, by: run, .active)
      await eventually { (LaunchDiary.stored(in: defaults).left ?? .distantPast) > Date(timeIntervalSinceNow: -60) }
    }
  }
}
