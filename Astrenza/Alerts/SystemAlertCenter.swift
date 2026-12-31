import Foundation
import NostrKit
import UserNotifications

/// iOS's own. What it hands out is no `Sendable`, so each question is asked and read off the main actor.
struct SystemAlertCenter: AlertCenter {
  func permission() async -> AlertPermission { await Self.readPermission() }
  func askPermission() async -> Bool { await Self.ask() }
  func show(_ card: AlertCard) async -> Bool { await Self.add(card) }
  func shown() async -> [ShownAlert] { await Self.readShown() }
  func takeAway(_ ids: [String]) {
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
  }

  @concurrent
  private nonisolated static func readPermission() async -> AlertPermission {
    switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
    case .notDetermined: .notAsked
    case .denied: .refused
    default: .given
    }
  }

  /// No badge: there is no number on the icon (decision 0017).
  @concurrent
  private nonisolated static func ask() async -> Bool {
    (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
  }

  @concurrent
  private nonisolated static func add(_ card: AlertCard) async -> Bool {
    let content = UNMutableNotificationContent()
    content.title = card.words.title
    content.subtitle = card.owner ?? ""
    content.body = card.words.body
    content.threadIdentifier = card.target?.account.hex ?? card.id
    content.userInfo = card.userInfo
    content.interruptionLevel = card.isPassive ? .passive : .active
    content.sound = card.hasSound ? .default : nil
    let request = UNNotificationRequest(identifier: card.id, content: content, trigger: nil)
    return (try? await UNUserNotificationCenter.current().add(request)) != nil
  }

  @concurrent
  private nonisolated static func readShown() async -> [ShownAlert] {
    await UNUserNotificationCenter.current().deliveredNotifications().compactMap { shown in
      let info = shown.request.content.userInfo
      guard let target = AlertCard.Target(info), let date = info[AlertCard.dateKey] as? Int64 else { return nil }
      return ShownAlert(id: shown.request.identifier, account: target.account, date: date)
    }
  }
}

extension AlertCard {
  fileprivate static let (accountKey, postKey, dateKey) = ("account", "post", "date")

  /// No text and no name: only what the app needs to find the thing again.
  fileprivate var userInfo: [String: Any] {
    guard let target else { return [:] }
    var info: [String: Any] = [Self.accountKey: target.account.hex, Self.dateKey: date]
    info[Self.postKey] = target.post?.hex
    return info
  }
}

extension AlertCard.Target {
  init?(_ info: [AnyHashable: Any]) {
    guard let account = (info[AlertCard.accountKey] as? String).flatMap(PublicKey.init(hex:)) else { return nil }
    self.init(account: account, post: (info[AlertCard.postKey] as? String).flatMap(EventID.init(hex:)))
  }
}
