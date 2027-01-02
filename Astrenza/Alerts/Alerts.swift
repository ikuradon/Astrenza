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
  /// What the settings show and change (`Alerts+Settings.swift`).
  var way = AlertWay.off
  /// iOS said no when a way was chosen, so it is off again.
  var wasRefused = false
  /// What iOS lets the app do, as it was read last.
  var permission = AlertPermission.given
  var mayRefresh = true
  /// When the relays of one of the accounts were asked last, and what each account chose.
  var lastLook: Int64?
  var choices: [PublicKey: AlertChoices] = [:]
  @ObservationIgnored let center: any AlertCenter
  @ObservationIgnored let schedule: AlertSchedule
  /// The second way.
  @ObservationIgnored let push: PushServers
  @ObservationIgnored let isInFront: () -> Bool
  /// What only an unlocked iPhone gives out cannot be read.
  @ObservationIgnored var isLocked = { !UIApplication.shared.isProtectedDataAvailable }
  @ObservationIgnored let now: () -> Int64
  @ObservationIgnored private var check: AlertCheck?
  @ObservationIgnored private var looking: Task<Void, Never>?
  /// The look that runs has made its sound.
  @ObservationIgnored var hasSounded = false
  /// What a tapped notification opens, until there are tabs to open it on.
  @ObservationIgnored var tapped: AlertCard.Target?

  init(
    backend: any AccountBackend, center: any AlertCenter = NoAlertCenter(), schedule: AlertSchedule = AlertSchedule(),
    isInFront: @escaping () -> Bool = { UIApplication.shared.applicationState != .background },
    now: @escaping () -> Int64 = { Int64(Date.now.timeIntervalSince1970) }
  ) {
    self.backend = backend
    books = AlertBooks(backend: backend)
    self.center = center
    self.schedule = schedule
    self.isInFront = isInFront
    self.now = now
    push = PushServers(backend: backend, center: center, now: now)
    way = usedWay
    push.choices = { [weak self] in self?.choices[$0] }
    push.sign = { [weak self] account, draft throws(WriteProblem) in
      guard let app = self?.app else { throw .notReady }
      return try await app.sign(draft, for: account)
    }
  }

  /// Nil: never chosen, or not to be read before the iPhone was unlocked for the first time.
  var storedWay: AlertWay? {
    (backend.preferences.object(forKey: AppPreferences.Name.alertWay.rawValue) as? String).flatMap(AlertWay.init)
  }

  /// The choice may be from a build that could receive push.
  private var usedWay: AlertWay { storedWay.map { $0 == .push && push.build == nil ? .wake : $0 } ?? .off }

  // MARK: When

  /// The app went to the background: from now on iOS may wake it.
  func appLeft() async {
    await askForLooks()
    await leaveNames()
    await keepUpPushesAway()
    #if DEBUG
      await lookInFixture()
      await showPushesInFixture()
    #endif
  }

  private func askForLooks() async {
    guard way.looks else { return }
    let time = now()
    for account in backend.accounts where books.book(of: account, at: time)?.choices.people.isEmpty == false {
      books.change(account, at: time) { $0.left(at: time) }
    }
    await schedule.request()
  }

  /// The app is in front again, perhaps from the settings of iOS.
  func appCame() async {
    endLook()
    await app?.sendWhatIsDue()
    push.takeCodes()
    if way != .off || wasRefused { await readPermission() }
    await keepUpPushes(mends: true)
  }

  /// iOS woke the app. The next time is asked for first of all: this one can be cut off at any moment.
  func wake() async {
    guard storedWay != .off else { return schedule.cancel() }
    await schedule.request()
    async let upkeep: Void = keepUpPushes()
    await withTaskCancellationHandler {
      await look()
    } onCancel: {
      Task { @MainActor in self.endLook() }
    }
    await upkeep
  }

  // MARK: The look for news

  /// Looks for news once, and returns when that has ended. Nothing happens in front, where the tabs' badges say what is
  /// new.
  func look(limits: AlertCheck.Limits = .init()) async {
    // iOS may have started the app before anything could be read (`LiveAccountBackend.canReadStores`).
    way = usedWay
    guard way.looks, !isInFront(), looking == nil else { return }
    let check = AlertCheck(backend: backend, app: { [weak self] in self?.app }, limits: limits, now: now)
    let looking = Task {
      // It could show nothing.
      guard await center.permission() == .given else { return }
      await check.run { account, news in await self.tell(news, of: account) }
    }
    (self.check, self.looking, hasSounded) = (check, looking, false)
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
}
