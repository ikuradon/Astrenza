import AlertCore
import Foundation
import NostrKit

/// A notification as iOS gets it (docs/spec.md, "Notifications").
struct AlertCard: Hashable, Sendable {
  /// What a tap opens: a post on the account's Mentions tab, or that tab.
  struct Target: Hashable, Sendable {
    let account: PublicKey
    var post: EventID?
  }

  /// The account and the event: the same thing takes its own place.
  let id: String
  /// Nil: a tap only opens the app.
  let target: Target?
  let words: AlertWords
  /// Whose it is, while several accounts are told of.
  var owner: String?
  /// Of the newest thing it tells of.
  let date: Int64
  let isPassive: Bool
  var hasSound = false

  init(_ notice: AlertNotice, of account: PublicKey) {
    let newest = notice.newest
    id = "\(account.hex).\(newest.event.hex)"
    target = Target(account: account, post: notice.isRest ? nil : newest.post)
    words = AlertWords(notice)
    date = newest.at
    isPassive = notice.isPassive
  }

  static let testID = "test"

  /// One to try, from the settings.
  static var test: AlertCard { AlertCard() }

  private init() {
    (id, target, words, date) = (Self.testID, nil, .test, 0)
    (isPassive, hasSound) = (false, true)
  }
}

/// One that is in the notification centre.
struct ShownAlert: Hashable, Sendable {
  let id: String
  let account: PublicKey
  let date: Int64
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
