import AlertCore
import Foundation
import NostrKit
import TimelineSources

/// Notifications shown, taken away again, and tapped (docs/spec.md, "Notifications").
extension Alerts {
  /// Hands the news of an account to iOS. Only what iOS took counts as told.
  func tell(_ news: [Alert], of account: PublicKey) async {
    let owner = await owner(of: account)
    let news = withoutPushed(news, to: account)
    for notice in AlertNotice.notices(of: news) {
      // The user came back meanwhile.
      guard !isInFront() else { return }
      var card = AlertCard(notice, of: account)
      // A message says nothing but that it came.
      card.owner = notice.newest.kind == .message ? nil : owner
      // One sound for all of a look.
      card.hasSound = !hasSounded && !card.isPassive
      guard await center.show(card) else { return }
      if card.hasSound { hasSounded = true }
      books.change(account, at: now()) { $0.announce(notice.alerts, at: now()) }
      await noteTold(notice.alerts, to: account, by: card.id)
    }
  }

  /// Its name, once more than one account is told of.
  func owner(of account: PublicKey) async -> String? {
    let told = backend.accounts.filter { books.book(of: $0, at: now())?.choices.tellsAnything == true }
    return told.count > 1 ? await backend.entry(for: account).title : nil
  }

  /// What the screens of an account let the notifications know.
  func hear(from tabs: AccountTabsModel) {
    let account = tabs.session.account
    tabs.mentions.wasRead = { [weak self] in self?.read(upTo: $0, in: $1, of: account) }
    tabs.messages.wasSeen = { [weak self] in self?.readMessages(of: account) }
    tabs.messages.beforeOwnCopy = { [weak self] in await self?.push.keepQuiet(about: $0, of: account) }
  }

  /// The Mentions tab showed up to this second what it lists: `shown`.
  func read(upTo second: Int64, in shown: MentionsShown = .everything, of account: PublicKey) {
    takeAway { card in
      card.target.account == account && card.date.map { $0 <= second } == true
        && (shown == .everything || !card.tellsOfActivity)
    }
  }

  /// Its messages are on screen.
  func readMessages(of account: PublicKey) { takeAway { $0.target.account == account && $0.target.tab == .messages } }

  /// The account left this device.
  func removed(_ account: PublicKey) {
    takeAway { $0.target.account == account }
    forgetPushes(to: account)
    push.leave(account)
    Task { await push.endLeft() }
  }

  private func takeAway(where isOver: @escaping (ShownAlert) -> Bool) { Task { await clear(where: isOver) } }

  func clear(where isOver: (ShownAlert) -> Bool) async {
    let ids = await center.shown().filter(isOver).map(\.id)
    if !ids.isEmpty { center.takeAway(ids) }
  }

  // MARK: A tap

  /// One was tapped. When that started the app, it waits for the tabs. One of another account waits for what is being
  /// written, too: its screens take the place of these, with every sheet over them.
  func tapped(_ target: AlertCard.Target) {
    tapped = target
    openTapped()
  }

  func openTapped() {
    guard let target = tapped, let app, app.isOpen else { return }
    guard !app.sheets.areWrittenIn || app.tabs?.session.account == target.account else { return }
    tapped = nil
    Task { await app.open(target) }
  }
}

extension AppModel {
  /// Shows what a notification told of, on a tab of its account. When the account is gone the app only opens.
  func open(_ target: AlertCard.Target) async {
    guard backend.accounts.contains(target.account) else { return }
    if !sheets.areWrittenIn { OpenSheets.atOnce { closeSheets() } }
    // Also for the one shown: a switch away from it may be waiting.
    await switchTo(target.account)
    guard let tabs, tabs.session.account == target.account else { return }
    OpenSheets.atOnce {
      tabs.openedAlerts += 1
      tabs.selection = target.tab
      if let post = target.post { return tabs.open(post: post, on: target.tab) }
      switch target.tab {
      case .mentions: tabs.mentionsPath = []
      case .messages: tabs.messagesPath = []
      // Home keeps its place and what is open over it.
      case .home, .search, .profile: break
      }
    }
  }

  /// Everything open over the tabs, whatever opened it. What the app has to say stays.
  func closeSheets() {
    WebLinks.closePage()
    PictureKeeper.shared.makeWay()
    sheets.close()
    removing = nil
    if case .asksToAdd = links.notice { links.notice = nil }
    if isAdding { cancelAdding() }
    guard let tabs else { return }
    tabs.isShowingSettings = false
    (tabs.timelines.isEditing, tabs.timelines.announced) = (false, nil)
    tabs.session.writer.closeSheets()
  }
}
