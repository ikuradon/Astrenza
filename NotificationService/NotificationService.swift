import AlertCore
import Foundation
import PushCore
import PushStore
import Synchronization
import UserNotifications

/// iOS starts this for every push of a push server, before it shows it, also while the app is closed and the iPhone
/// locked (docs/spec.md, "Push servers"; decision 0020). The push is opened with the keys of this phone and put into
/// words; what is in it, and what of it is said, `PushReader` and `AlertWords` decide.
///
/// It asks nobody, writes nothing but its own file, and no key of an account is within its reach. iOS ends it beyond
/// some 24 MB, so neither the database nor SwiftUI nor what connects to relays is linked here.
final class NotificationService: UNNotificationServiceExtension {
  private let lock = NSLock()
  private var card = PushCard()
  /// Nil once iOS has its answer, which it takes one time.
  private var answer: ((UNNotificationContent) -> Void)?

  override func didReceive(
    _ request: UNNotificationRequest, withContentHandler answer: @escaping (UNNotificationContent) -> Void
  ) {
    lock.withLock { self.answer = answer }
    var card = Self.open(request.content.userInfo["wp"] as? String)
    lock.withLock { self.card = card }
    Self.clearPlace(for: &card)
    lock.withLock { self.card = card }
    handOut()
  }

  /// The time iOS gives is over: what there is until now is shown.
  override func serviceExtensionTimeWillExpire() { handOut() }

  private func handOut() {
    let (answer, card) = lock.withLock {
      defer { self.answer = nil }
      return (self.answer, self.card)
    }
    let content = UNMutableNotificationContent()
    content.show(card)
    answer?(content)
  }

  private static func open(_ body: String?) -> PushCard {
    func setting(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }
    // Before the iPhone was unlocked for the first time neither can be read.
    guard let folder = PushFolder(group: setting("AstrenzaAppGroup")),
      let records = try? KeychainPushRecordStore(group: setting("AstrenzaPushKeychainGroup")).records()
    else { return PushCard() }
    return folder.open(body, with: records, at: Int64(Date.now.timeIntervalSince1970))
  }

  /// Takes away the notification of the same thing that is there, whoever showed it.
  private static func clearPlace(for card: inout PushCard) {
    let center = UNUserNotificationCenter.current()
    let found = Mutex<[(id: String, link: AlertLink?)]>([])
    let isAnswered = DispatchSemaphore(value: 0)
    center.getDeliveredNotifications { notifications in
      let shown = notifications.map { ($0.request.identifier, AlertLink($0.request.content.userInfo)) }
      found.withLock { $0 = shown }
      isAnswered.signal()
    }
    // Two of the same are better than none.
    guard isAnswered.wait(timeout: .now() + 5) == .success else { return }
    let shown = found.withLock { $0 }
    let old = card.takePlaces(among: shown.map(\.link)).map { shown[$0].id }
    if !old.isEmpty { center.removeDeliveredNotifications(withIdentifiers: old) }
  }
}
