import AlertCore
import UIKit
import UserNotifications

/// There for the notifications alone: iOS tells of a tap on one only a delegate that stands before the launch has ended,
/// and hands a device token and a silent push to nobody else. SwiftUI has no place for either (decision 0017).
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  // The token is asked for when somebody registers at a push server, and while somebody is registered, as it may change.

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
    AppParts.alerts.push.deviceCame(token)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
    AppParts.alerts.push.deviceCame(nil)
  }

  /// The one push nobody sees: the bridge's code, with which this phone shows that it is the one the token names.
  func application(
    _ application: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any],
    fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    let code = info["np_challenge"] as? String
    guard let code, code.utf8.count <= 200 else { return done(.noData) }
    let push = AppParts.alerts.push
    push.codeCame(code)
    // While the app is away, iOS lets it go on only until it says that it is done.
    Task {
      await push.phoneIsFree()
      done(.newData)
    }
  }
}

/// With completion handlers: those that are `async` are answered off the main thread, where UIKit stops the app.
extension AppDelegate: UNUserNotificationCenterDelegate {
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler done: @escaping () -> Void
  ) {
    if let target = AlertLink(response.notification.request.content.userInfo).map(AlertCard.Target.init) {
      Task { @MainActor in AppParts.alerts.tapped(target) }
    }
    done()
  }

  /// In front nothing is shown but the one to try: the tab's badge says what is new. What came by push still has to be
  /// told, or is for the app alone.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let link = AlertLink(notification.request.content.userInfo)
    if link == nil || link?.server != nil { Task { @MainActor in AppParts.alerts.pushCame(link) } }
    done(notification.request.identifier == AlertCard.testID ? [.banner, .list, .sound] : [])
  }
}
