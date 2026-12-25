import Foundation
import Sync

extension SyncSettings.Problem {
  /// What keeps the settings from being saved, in the words the user reads. A relay is named as a refusal names it
  /// (`SettingsModel.echo`).
  @MainActor var message: String {
    switch self {
    case .notPositive: String(localized: "Every number must be at least 1.")
    case .budgetsOutOfOrder: String(localized: "The mobile data budget must not exceed the relay budget.")
    case .noBootstrapRelays: String(localized: "At least one bootstrap relay is needed.")
    case .tooManyBootstrapRelays:
      String(localized: "At most \(SyncSettings.maximumBootstrapRelays) bootstrap relays can be used.")
    case .unusableRelay(let text): String(localized: "Not a usable relay: \(SettingsModel.echo(text))")
    case .duplicateRelay(let text): String(localized: "Listed twice: \(SettingsModel.echo(text))")
    case .onlyIndexRelays:
      String(localized: "Keep at least one relay that is not an index relay. Index relays only answer lookups.")
    case .noNonJapaneseRelay:
      String(localized: "Keep at least one relay outside Japan that is not an index relay.")
    }
  }
}
