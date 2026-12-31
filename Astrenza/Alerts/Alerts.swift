import AlertCore
import Foundation
import NostrKit
import Observation
import UIKit

/// The notifications of the app (docs/spec.md, "Notifications"; decision 0017), one for the process and all accounts:
/// iOS may start the app in the background to look for news, without a window and so without an `AppModel`.
@MainActor @Observable
final class Alerts {
  @ObservationIgnored let backend: any AccountBackend
  @ObservationIgnored let books: AlertBooks
  /// The app's screens, once it has some.
  @ObservationIgnored weak var app: AppModel?
  private(set) var way: AlertWay
  @ObservationIgnored let isInFront: () -> Bool
  @ObservationIgnored let now: () -> Int64
  @ObservationIgnored private var check: AlertCheck?
  @ObservationIgnored private var looking: Task<Void, Never>?

  init(
    backend: any AccountBackend,
    isInFront: @escaping () -> Bool = { UIApplication.shared.applicationState != .background },
    now: @escaping () -> Int64 = { Int64(Date.now.timeIntervalSince1970) }
  ) {
    self.backend = backend
    books = AlertBooks(backend: backend)
    self.isInFront = isInFront
    self.now = now
    way = Self.storedWay(in: backend.preferences)
  }

  private static func storedWay(in preferences: any PreferenceStore) -> AlertWay {
    (preferences.object(forKey: AppPreferences.Name.alertWay.rawValue) as? String).flatMap(AlertWay.init) ?? .off
  }

  // MARK: The look for news

  /// Looks for news once, and returns when that has ended. Nothing happens in front, where the tabs' badges say what is
  /// new.
  func look(limits: AlertCheck.Limits = .init()) async {
    // iOS may have started the app before anything could be read (`LiveAccountBackend.canReadStores`).
    way = Self.storedWay(in: backend.preferences)
    guard way == .wake, !isInFront(), looking == nil else { return }
    let check = AlertCheck(backend: backend, app: { [weak self] in self?.app }, limits: limits, now: now)
    let looking = Task { await check.run { account, news in self.tell(news, of: account) } }
    (self.check, self.looking) = (check, looking)
    await looking.value
    (self.check, self.looking) = (nil, nil)
  }

  /// The look that runs ends early.
  func endLook() { check?.end() }

  /// Returns once no look runs, so that no session is started, left or taken away while another sync asks for its
  /// account. The user in front of the app does not wait for the relays.
  func lookEnded() async {
    if isInFront() { endLook() }
    await looking?.value
  }

  private func tell(_ news: [Alert], of account: PublicKey) {
    books.change(account, at: now()) { $0.announce(news, at: now()) }
  }
}
