import UIKit
import UserNotifications

/// There for the notifications alone: iOS tells of a tap on one only a delegate that stands before the launch has ended,
/// and SwiftUI has no place for it (decision 0017).
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }
}

/// With completion handlers: those that are `async` are answered off the main thread, where UIKit stops the app.
extension AppDelegate: UNUserNotificationCenterDelegate {
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler done: @escaping () -> Void
  ) {
    if let target = AlertCard.Target(response.notification.request.content.userInfo) {
      Task { @MainActor in AppParts.alerts.tapped(target) }
    }
    done()
  }

  /// In front nothing is shown but the one to try: the tab's badge says what is new.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
  ) { done(notification.request.identifier == AlertCard.testID ? [.banner, .list, .sound] : []) }
}
