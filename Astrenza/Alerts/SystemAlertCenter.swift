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
      return AlertCard.Target(info).map {
        ShownAlert(
          id: shown.request.identifier, target: $0, date: info[AlertCard.dateKey] as? Int64,
          tellsOfActivity: info[AlertCard.activityKey] as? Bool == true)
      }
    }
  }
}

extension AlertCard {
  fileprivate static let (accountKey, tabKey, postKey, dateKey) = ("account", "tab", "post", "date")
  fileprivate static let activityKey = "activity"

  /// No text and no name: only what the app needs to find the thing again.
  var userInfo: [String: Any] {
    guard let target else { return [:] }
    var info: [String: Any] = [Self.accountKey: target.account.hex, Self.tabKey: target.tab.rawValue]
    (info[Self.postKey], info[Self.dateKey]) = (target.post?.hex, date)
    if tellsOfActivity { info[Self.activityKey] = true }
    return info
  }
}

extension AlertCard.Target {
  init?(_ info: [AnyHashable: Any]) {
    guard let account = (info[AlertCard.accountKey] as? String).flatMap(PublicKey.init(hex:)) else { return nil }
    self.init(account: account, post: (info[AlertCard.postKey] as? String).flatMap(EventID.init(hex:)))
    tab = (info[AlertCard.tabKey] as? String).flatMap(AccountTabsModel.Tab.init) ?? tab
  }
}
