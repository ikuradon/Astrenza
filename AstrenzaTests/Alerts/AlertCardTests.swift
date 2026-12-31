import AlertCore
import Foundation
import NostrKit
import Testing

@testable import Astrenza

/// Notifications handed to iOS, taken away again and tapped (docs/spec.md, "Notifications").
@MainActor @Suite(.hangCap)
struct AlertCardTests {
  private final class Center: AlertCenter {
    var takes = true
    var cards: [AlertCard] = []

    func permission() async -> AlertPermission { .given }
    func askPermission() async -> Bool { true }
    func show(_ card: AlertCard) async -> Bool {
      if takes { cards.append(card) }
      return takes
    }
    func shown() async -> [ShownAlert] {
      cards.map { ShownAlert(id: $0.id, account: $0.target.account, date: $0.date) }
    }
    func takeAway(_ ids: [String]) { cards.removeAll { ids.contains($0.id) } }
  }

  private let center = Center()
  private let now: Int64 = 1_800_000_000
  private let alerts: Alerts
  private let first: PublicKey
  private let second: PublicKey

  init() throws {
    let backend = try #require(
      FixtureAccountBackend.fromLaunchArguments([FixtureAccountBackend.launchArgument, "account-two"]))
    alerts = Alerts(backend: backend, center: center, isInFront: { false }, now: { [now] in now })
    try #require(backend.accounts.count == 2)
    (first, second) = (backend.accounts[0], backend.accounts[1])
  }

  private func alert(_ kind: AlertKind, of account: PublicKey, _ number: Int) throws -> Alert {
    let id = try #require(EventID(hex: String(repeating: "0", count: 62) + "\(10 + number)"))
    return Alert(
      account: account, kind: kind, event: id, person: account, name: "Somebody", post: id, text: nil,
      at: now - 100 + Int64(number))
  }

  private func isAnnounced(_ alert: Alert) -> Bool {
    alerts.books.book(of: alert.account, at: now)?.isAnnounced(alert.event) == true
  }

  @Test func aLookSoundsOnceAndSaysWhoseItIs() async throws {
    try await alerts.tell([alert(.reaction, of: first, 1), alert(.reply, of: first, 2)], of: first)
    try await alerts.tell([alert(.mention, of: second, 3)], of: second)
    #expect(center.cards.map(\.isPassive) == [true, false, false])
    #expect(center.cards.map(\.hasSound) == [false, true, false])
    #expect(center.cards.map(\.owner) == [await title(first), await title(first), await title(second)])
    // Only one of them is told of: its name says nothing any more.
    alerts.books.change(second, at: now) { book in
      var choices = book.choices
      choices.isOn = false
      book.choose(choices, at: now)
    }
    try await alerts.tell([alert(.zap, of: first, 4)], of: first)
    #expect(center.cards.last?.owner == nil)
  }

  private func title(_ account: PublicKey) async -> String { await alerts.backend.entry(for: account).title }

  /// What iOS did not take is told at the next look.
  @Test func onlyWhatIOSTookCountsAsTold() async throws {
    let reply = try alert(.reply, of: first, 1)
    center.takes = false
    await alerts.tell([reply], of: first)
    #expect(!isAnnounced(reply))
    center.takes = true
    await alerts.tell([reply], of: first)
    #expect(isAnnounced(reply))
  }

  @Test func whatWasReadAndWhoIsGoneLeaveTheNotificationCentre() async throws {
    let read = try alert(.reply, of: first, 1)
    let (unread, others) = try (alert(.reply, of: first, 2), alert(.reply, of: second, 1))
    await alerts.tell([read, unread], of: first)
    await alerts.tell([others], of: second)
    alerts.read(upTo: read.at, of: first)
    await eventually { center.cards.map(\.target.post) == [unread.event, others.event] }
    alerts.removed(first)
    await eventually { center.cards.map(\.target.post) == [others.event] }
  }

  /// A tap that started the app comes before there is a screen.
  @Test func aTapOpensThePostOfItsAccountOnceThereAreTabs() async throws {
    let post = try alert(.reply, of: second, 1).event
    alerts.tapped(AlertCard.Target(account: second, post: post))
    let app = AppModel(alerts: alerts)
    #expect(app.tabs?.session.account == first)
    let launch = Task { await app.launch() }
    await eventually { app.tabs?.mentionsPath.last?.target == .post(post) }
    #expect(app.tabs?.session.account == second)
    #expect(app.tabs?.selection == .mentions)
    // A zap for the person has no post: the tab itself. One of an account that is gone opens nothing.
    alerts.tapped(AlertCard.Target(account: second))
    await eventually { app.tabs?.mentionsPath.isEmpty == true }
    app.tabs?.selection = .home
    let gone = try #require(PublicKey(hex: String(repeating: "ab", count: 32)))
    await app.open(AlertCard.Target(account: gone))
    #expect(app.tabs?.selection == .home)
    await launch.value
    await app.tabs?.session.stop()
  }
}
