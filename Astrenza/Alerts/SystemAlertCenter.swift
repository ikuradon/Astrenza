import AlertCore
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
      AlertLink(shown.request.content.userInfo).map {
        ShownAlert(
          id: shown.request.identifier, target: AlertCard.Target($0), date: $0.date, tellsOfActivity: $0.isActivity,
          event: $0.event)
      }
    }
  }
}

extension AlertCard {
  /// No text and no name (`AlertLink`).
  var userInfo: [String: Any] {
    guard let target else { return [:] }
    var link = AlertLink(
      account: target.account, tab: AlertLink.Tab(rawValue: target.tab.rawValue) ?? .mentions, post: target.post)
    (link.event, link.date, link.isActivity) = (event, date, tellsOfActivity)
    return link.info
  }
}

extension AlertCard.Target {
  init(_ link: AlertLink) {
    self.init(
      account: link.account, tab: AccountTabsModel.Tab(rawValue: link.tab.rawValue) ?? .mentions, post: link.post)
  }
}
