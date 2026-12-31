import AlertCore
import Foundation
import NostrKit
import UIKit

/// What the pages of the settings show and change (docs/spec.md, "Notifications").
extension Alerts {
  /// Why nothing comes although it was chosen: iOS has to be told otherwise.
  enum Trouble {
    case notAllowed
    case noBackgroundRefresh
  }

  /// Nothing without a way, but right after iOS said no to one.
  var trouble: Trouble? {
    if way == .off { return wasRefused ? .notAllowed : nil }
    if permission != .given { return .notAllowed }
    return mayRefresh ? nil : .noBackgroundRefresh
  }

  /// Chooses how notifications come. This is the one place where iOS asks the user whether they may: without a yes it
  /// stays off.
  func choose(_ chosen: AlertWay) async {
    guard chosen != way else { return }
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
    // What came until now is no news, whenever a relay brings it.
    for account in backend.accounts { change(account) { _ in } }
    await readState()
  }

  private func keepWay() {
    backend.preferences.set(way.rawValue, forKey: AppPreferences.Name.alertWay.rawValue)
  }

  /// What was perhaps changed in the settings of iOS.
  func readPermission() async {
    permission = await center.permission()
    if permission == .given { wasRefused = false }
    // It may be switched off in Low Power Mode alone, which the page tells of anyway. Where it is restricted, the user
    // cannot change it.
    mayRefresh =
      UIApplication.shared.backgroundRefreshStatus != .denied || ProcessInfo.processInfo.isLowPowerModeEnabled
  }

  /// All that the pages show.
  func readState() async {
    await readPermission()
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
    if let book { choices[account] = book.choices }
  }

  /// Shows one now, in front too.
  func sendTest() async { _ = await center.show(.test) }
}
