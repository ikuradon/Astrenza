import AlertCore
import Foundation
import NostrKit

/// A notification as iOS gets it (docs/spec.md, "Notifications").
struct AlertCard: Hashable, Sendable {
  /// What a tap opens: a tab of the account, with a post on Mentions.
  struct Target: Hashable, Sendable {
    let account: PublicKey
    var tab = AccountTabsModel.Tab.mentions
    var post: EventID?
  }

  /// The account and the event: the same thing takes its own place. Messages have one place for all of them.
  let id: String
  /// Nil: a tap only opens the app.
  let target: Target?
  /// The one thing it tells of: where a push server told of it too, one of the two is taken away.
  let event: EventID?
  let words: AlertWords
  /// Whose it is, while several accounts are told of.
  var owner: String?
  /// Of the newest thing the Mentions tab lists; nil: reading that tab does not take it away.
  let date: Int64?
  /// Somebody reacted, reposted or zapped: the tab can leave that out.
  let tellsOfActivity: Bool
  let isPassive: Bool
  var hasSound = false

  init(_ notice: AlertNotice, of account: PublicKey) {
    let newest = notice.newest
    let mentions = notice.alerts.filter(\.kind.isInMentions)
    let isMessage = newest.kind == .message
    id = isMessage ? "\(account.hex).messages" : "\(account.hex).\(newest.event.hex)"
    // The rest of the chosen people's posts is in Home, as far as the account follows them.
    let tab: AccountTabsModel.Tab = isMessage ? .messages : notice.isRest && mentions.isEmpty ? .home : .mentions
    target = Target(account: account, tab: tab, post: notice.isRest ? nil : newest.post)
    event = isMessage || notice.alerts.count > 1 ? nil : newest.event
    words = AlertWords(notice)
    date = mentions.map(\.at).max()
    tellsOfActivity = mentions.contains { [.reaction, .repost, .zap].contains($0.kind) }
    isPassive = notice.isPassive
  }

  static let testID = "test"

  /// One to try, from the settings.
  static var test: AlertCard { AlertCard() }

  private init() {
    (id, target, event, words, date) = (Self.testID, nil, nil, .test, nil)
    (tellsOfActivity, isPassive, hasSound) = (false, false, true)
  }
}

/// One that is in the notification centre.
struct ShownAlert: Hashable, Sendable {
  let id: String
  let target: AlertCard.Target
  let date: Int64?
  let tellsOfActivity: Bool
  /// As in `AlertCard`.
  let event: EventID?
}

enum AlertPermission: Sendable { case notAsked, given, refused }

/// The notification centre; nothing in tests.
@MainActor
protocol AlertCenter {
  func permission() async -> AlertPermission
  /// iOS asks the user, but only once: later it answers by itself. False: not allowed.
  func askPermission() async -> Bool
  /// False: iOS did not take it.
  func show(_ card: AlertCard) async -> Bool
  func shown() async -> [ShownAlert]
  func takeAway(_ ids: [String])
}

struct NoAlertCenter: AlertCenter {
  func permission() async -> AlertPermission { .notAsked }
  func askPermission() async -> Bool { false }
  func show(_ card: AlertCard) async -> Bool { false }
  func shown() async -> [ShownAlert] { [] }
  func takeAway(_ ids: [String]) {}
}
