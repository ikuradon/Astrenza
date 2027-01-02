import AlertCore
import Foundation
import NostrKit
import Testing

@testable import Astrenza

/// How notifications are turned on (docs/spec.md, "Notifications").
@MainActor
struct AlertSettingsTests {
  private let center = FakeAlertCenter()
  private let backend: FixtureAccountBackend

  init() throws {
    backend = try #require(
      FixtureAccountBackend.fromLaunchArguments([FixtureAccountBackend.launchArgument, "account-two"]))
  }

  private func alerts(at now: Int64) -> Alerts {
    Alerts(backend: backend, center: center, isInFront: { false }, now: { now })
  }

  /// Without iOS's yes nothing could be shown: it is off again, and says where that is changed.
  @Test func aNoOfIOSTurnsItOffAgain() async {
    let alerts = alerts(at: 1_800_000_000)
    center.allows = false
    await alerts.choose(.wake)
    #expect(alerts.way == .off)
    #expect(alerts.trouble == .notAllowed)
    #expect(self.alerts(at: 1_800_000_000).way == .off)
    center.allows = true
    await alerts.choose(.wake)
    #expect(alerts.way == .wake)
    #expect(alerts.trouble == nil)
    #expect(self.alerts(at: 1_800_000_000).way == .wake)
    // Taken away later, in iOS's settings.
    center.allows = false
    await alerts.appCame()
    #expect(alerts.way == .wake)
    #expect(alerts.trouble == .notAllowed)
  }

  /// A parent or an administrator can keep iOS from waking the app. The user cannot change that, but has to hear of it.
  @Test func aRestrictedBackgroundRefreshIsSaid() async {
    let alerts = alerts(at: 1_800_000_000)
    alerts.refreshStatus = { .restricted }
    await alerts.choose(.wake)
    #expect(alerts.trouble == .refreshRestricted && alerts.way == .wake)
    alerts.refreshStatus = { .available }
    await alerts.appCame()
    #expect(alerts.trouble == nil)
  }

  /// A backup brings the choice to a new iPhone, and not the permission.
  @Test func aChoiceFromABackupStillNeedsTheYesOfIOS() async throws {
    let now: Int64 = 1_800_000_000
    let account = try #require(backend.accounts.last)
    await alerts(at: now - 5_000).choose(.wake)
    center.wasAsked = false
    let alerts = alerts(at: now)
    await alerts.appCame()
    #expect(alerts.trouble == .notAsked && alerts.way == .wake)
    await alerts.allow()
    #expect(alerts.trouble == nil && center.wasAsked)
    #expect(alerts.books.book(of: account, at: now)?.newsBegins(at: now) == now)
  }

  /// Somebody is chosen while notifications are off too, and an account has room for 20.
  @Test func aBellSaysWhyItDoesNotRing() async throws {
    let alerts = alerts(at: 1_800_000_000)
    let account = try #require(backend.accounts.first)
    let people = (200...220).map(FixtureData.key)
    #expect(alerts.setBell(true, on: people[0], for: account) == .off)
    #expect(!alerts.hasBell(people[0], for: account))
    await alerts.choose(.wake)
    #expect(alerts.hasBell(people[0], for: account))
    for person in people[1..<20] { #expect(alerts.setBell(true, on: person, for: account) == nil) }
    #expect(alerts.setBell(true, on: people[20], for: account) == .full)
    #expect(!alerts.hasBell(people[20], for: account))
    #expect(alerts.setBell(false, on: people[0], for: account) == nil)
    #expect(alerts.setBell(true, on: people[20], for: account) == nil)
    #expect(self.alerts(at: 1_800_000_000).books.book(of: account, at: 0)?.choices.people == Array(people[1...]))
    alerts.change(account) { $0.isOn = false }
    #expect(alerts.setBell(true, on: people[1], for: account) == .off)
  }

  /// What came before is not told, neither when it is turned on nor when an account chooses more.
  @Test func turningItOnTellsNothingOld() async throws {
    let now: Int64 = 1_800_000_000
    let account = try #require(backend.accounts.last)
    _ = AlertBooks(backend: backend).book(of: account, at: now - 5_000)
    await alerts(at: now).choose(.wake)
    #expect(AlertBooks(backend: backend).book(of: account, at: now)?.newsBegins(at: now) == now)
    let later = alerts(at: now + 100)
    later.change(account) { $0.kinds.insert(.reaction) }
    let book = AlertBooks(backend: backend).book(of: account, at: now + 100)
    #expect(book?.newsBegins(at: now + 100) == now + 100)
    #expect(book?.choices.kinds == [.reply, .mention, .quote, .zap, .reaction])
  }
}
