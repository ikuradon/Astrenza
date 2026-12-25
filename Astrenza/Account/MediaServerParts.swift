import AccountKeys
import Foundation
import MediaServerCore
import NostrKit
import RelayPool
import Resolvers

/// What the accounts' preview servers are asked with (docs/spec.md, "Preview server"): the sign-ins kept on this device,
/// and the way there.
struct MediaServerParts {
  let signIns: any MediaServerSignInStore
  let environment: MediaServerEnvironment
  /// How long a server may fail before the app says a word.
  var patience: Duration = .seconds(70)

  static let live = MediaServerParts(
    signIns: KeychainMediaServerSignInStore(),
    environment: .live(userAgent: RelayPoolConfiguration(seed: 0).userAgent, meter: .app))
}

extension AccountBackend {
  /// How the account's pictures come to this phone, by its own settings and its own sign-in.
  func pictureRoute(for account: PublicKey, network: PictureNetwork) -> PictureRoute {
    PictureRoute(
      account: account, settings: mediaServerSettings(of: account), network: network, store: mediaServers.signIns,
      environment: mediaServers.environment)
  }

  private func mediaServerSettings(of account: PublicKey) -> MediaServerSettings {
    let kept = try? records(for: account).accountSettings(name: MediaServerSettings.storeName, account: account)
    return kept.flatMap { try? JSONDecoder().decode(MediaServerSettings.self, from: $0) } ?? MediaServerSettings()
  }

  func save(_ settings: MediaServerSettings, for account: PublicKey) throws {
    try records(for: account).saveAccountSettings(
      try JSONEncoder().encode(settings), name: MediaServerSettings.storeName, account: account)
  }
}
