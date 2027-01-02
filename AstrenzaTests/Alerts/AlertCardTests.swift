import AlertCore
import Foundation
import NostrKit
import Testing

@testable import Astrenza

/// Notifications handed to iOS, taken away again and tapped (docs/spec.md, "Notifications").
@MainActor @Suite(.hangCap)
struct AlertCardTests {
  private let center = FakeAlertCenter()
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
    for account in backend.accounts { _ = alerts.books.book(of: account, at: now - 1_000) }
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
    await eventually { center.cards.map(\.target?.post) == [unread.event, others.event] }
    alerts.removed(first)
    await eventually { center.cards.map(\.target?.post) == [others.event] }
  }

  /// Mentions without reactions did not show the one this tells of.
  @Test func whatMentionsLeavesOutWasNotRead() async throws {
    let (reaction, reply) = try (alert(.reaction, of: first, 1), alert(.reply, of: first, 2))
    await alerts.tell([reaction, reply], of: first)
    alerts.read(upTo: reply.at, in: .written, of: first)
    await eventually { center.cards.map(\.id) == ["\(first.hex).\(reaction.event.hex)"] }
    alerts.read(upTo: reply.at, of: first)
    await eventually { center.cards.isEmpty }
  }

  /// Two of them take one place, and neither what iOS is handed nor what a relay could be asked for names anybody. Reading
  /// Mentions leaves it there.
  @Test func aMessageSaysThatItCameAndNothingElse() async throws {
    let wraps = try [1, 2].map { try alert(.message, of: first, $0).event }
    let messages = wraps.map { Alert(messageIn: $0, to: first, seenAt: now) }
    let reply = try alert(.reply, of: first, 3)
    await alerts.tell([reply, messages[0]], of: first)
    await alerts.tell([messages[1]], of: first)
    let shown = center.cards.filter { $0.target?.tab == .messages }
    #expect(Set(shown.map(\.id)) == ["\(first.hex).messages"])
    for card in shown {
      #expect(card.words.title == "New message" && card.words.body.isEmpty && card.owner == nil)
      #expect(card.userInfo as? [String: String] == ["account": first.hex, "tab": "messages"])
    }
    #expect(messages.allSatisfy(isAnnounced))
    alerts.read(upTo: now, of: first)
    await eventually { center.cards.allSatisfy { $0.target?.tab == .messages } }
    #expect(!center.cards.isEmpty)
    alerts.readMessages(of: first)
    await eventually { center.cards.isEmpty }
  }

  /// The posts of the chosen are on no tab of their own: what is left of them after four opens Home, and Mentions takes
  /// none of them away.
  @Test func newPostsStayUntilTheyAreTapped() async throws {
    let posts = try (1...6).map { try alert(.post, of: first, $0) }
    await alerts.tell(posts, of: first)
    #expect(center.cards.map(\.words.title) == ["2 more"] + Array(repeating: "Somebody posted", count: 4))
    #expect(center.cards.first?.target == AlertCard.Target(account: first, tab: .home))
    #expect(center.cards.last?.target == AlertCard.Target(account: first, post: posts.last?.event))
    #expect(center.cards.allSatisfy { $0.date == nil })
  }

  /// A tap that started the app comes before there is a screen.
  @Test func aTapOpensThePostOfItsAccountOnceThereAreTabs() async throws {
    let post = try alert(.reply, of: second, 1).event
    alerts.tapped(AlertCard.Target(account: second, post: post))
    let app = AppModel(alerts: alerts)
    #expect(app.tabs?.session.account == first)
    let launch = Task { await app.launch() }
    await eventually { app.tabs?.mentionsPath.last?.target == .post(.id(post)) }
    #expect(app.tabs?.session.account == second)
    #expect(app.tabs?.selection == .mentions)
    // A zap for the person has no post: the tab itself. One of an account that is gone opens nothing.
    alerts.tapped(AlertCard.Target(account: second))
    await eventually { app.tabs?.mentionsPath.isEmpty == true }
    alerts.tapped(AlertCard.Target(account: second, tab: .messages))
    await eventually { app.tabs?.selection == .messages }
    app.tabs?.selection = .home
    let gone = try #require(PublicKey(hex: String(repeating: "ab", count: 32)))
    await app.open(AlertCard.Target(account: gone))
    #expect(app.tabs?.selection == .home)
    await launch.value
    await app.tabs?.session.stop()
  }

  /// Another account's screens take the place of those shown, and of every sheet over them.
  @Test func aTapForAnotherAccountWaitsUntilNothingIsBeingWritten() async throws {
    let app = AppModel(alerts: alerts)
    await app.launch()
    let writer = try #require(app.tabs?.session.writer)
    let (editor, field) = (UUID(), UUID())
    writer.isEditingProfile = true
    app.sheets.mark(editor, true)
    app.sheets.mark(field, true)
    let post = try alert(.reply, of: second, 1).event
    alerts.tapped(AlertCard.Target(account: second, post: post))
    app.sheets.isGone(field)
    #expect(alerts.tapped?.post == post && app.tabs?.session.account == first && writer.isEditingProfile)
    app.sheets.isGone(editor)
    await eventually { app.tabs?.mentionsPath.last?.target == .post(.id(post)) }
    #expect(app.tabs?.session.account == second && alerts.tapped == nil)
    await app.tabs?.session.stop()
  }

  /// Whatever is open over the tabs would hide the post. What is being written stays, and the post waits below it.
  @Test(arguments: [false, true])
  func openSheetsMakeWayForThePostUnlessWrittenIn(isWriting: Bool) async throws {
    let app = AppModel(alerts: alerts)
    await app.launch()
    let tabs = try #require(app.tabs)
    let writer = tabs.session.writer
    (tabs.isShowingSettings, tabs.timelines.isEditing) = (true, true)
    writer.lists.choosing = ListedPerson(id: second, name: "Somebody")
    writer.isEditingProfile = true
    app.add()
    if isWriting { app.sheets.mark(UUID(), true) }
    let closings = app.sheets.closings
    let post = try alert(.reply, of: first, 1).event
    alerts.tapped(AlertCard.Target(account: first, post: post))
    await eventually { tabs.mentionsPath.last?.target == .post(.id(post)) }
    let open = [
      tabs.isShowingSettings, tabs.timelines.isEditing, writer.lists.choosing != nil, writer.isEditingProfile,
      app.isAdding, app.sheets.closings == closings,
    ]
    #expect(open == Array(repeating: isWriting, count: 6))
    await tabs.session.stop()
  }
}
