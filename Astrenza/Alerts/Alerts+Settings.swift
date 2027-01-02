import AlertCore
import Foundation
import NostrKit
import UIKit

/// What the pages of the settings show and change (docs/spec.md, "Notifications").
extension Alerts {
  /// Why nothing comes although it was chosen.
  enum Trouble {
    /// The choice came from another iPhone with a backup, the permission did not: iOS never asked here.
    case notAsked
    case notAllowed
    case noBackgroundRefresh
    /// A parent or an administrator switched it off, and the user cannot change it.
    case refreshRestricted
  }

  /// Nothing without a way, but right after iOS said no to one.
  var trouble: Trouble? {
    if way == .off { return wasRefused ? .notAllowed : nil }
    return switch permission {
    case .notAsked: .notAsked
    case .refused: .notAllowed
    case .given: refreshTrouble
    }
  }

  /// Chooses how notifications come. Here iOS asks the user whether they may, and else only in `allow()`: without a yes
  /// it stays off.
  func choose(_ chosen: AlertWay) async {
    guard chosen != way else { return }
    // No server sends anything once another way is chosen.
    if way == .push { leavePushes() }
    (way, wasRefused) = (chosen, false)
    if chosen == .off {
      keepWay()
      schedule.cancel()
      return endLook()
    }
    guard await center.askPermission() else {
      (way, wasRefused) = (.off, true)
      return
    }
    // It was turned off again behind the question.
    guard way == chosen else { return }
    keepWay()
    beginNow()
    await readState()
  }

  /// Has iOS ask when it never did although a way was chosen.
  func allow() async {
    if await center.askPermission() { beginNow() }
    await readState()
  }

  /// What came until now is no news, whenever a relay brings it.
  private func beginNow() {
    for account in backend.accounts { change(account) { _ in } }
  }

  private func keepWay() {
    backend.preferences.set(way.rawValue, forKey: AppPreferences.Name.alertWay.rawValue)
  }

  /// What was perhaps changed in the settings of iOS.
  func readPermission() async {
    permission = await center.permission()
    if permission == .given { wasRefused = false }
    refreshTrouble =
      switch refreshStatus() {
      case .restricted: .refreshRestricted
      // It may be switched off in Low Power Mode alone, which the page tells of anyway.
      case .denied where !ProcessInfo.processInfo.isLowPowerModeEnabled: .noBackgroundRefresh
      default: nil
      }
  }

  /// All that the pages show.
  func readState() async {
    readChoices()
    await readPermission()
  }

  /// What the accounts chose, which waits for nothing: iOS may take long to say what it allows.
  func readChoices() {
    let kept = backend.accounts.compactMap { account in books.book(of: account, at: now()).map { (account, $0) } }
    choices = Dictionary(uniqueKeysWithValues: kept.map { ($0, $1.choices) })
    lastLook = kept.compactMap(\.1.askedAt).max()
  }

  func choices(of account: PublicKey) -> AlertChoices { choices[account] ?? AlertChoices() }

  func change(_ account: PublicKey, _ change: (inout AlertChoices) -> Void) {
    let time = now()
    let book = books.change(account, at: time) { book in
      var choices = book.choices
      change(&choices)
      book.choose(choices, at: time)
    }
    guard let book else { return }
    choices[account] = book.choices
    if !book.choices.isOn { push.silence(account) }
  }

  /// Shows one now, in front too.
  func sendTest() async { _ = await center.show(.test) }
}
