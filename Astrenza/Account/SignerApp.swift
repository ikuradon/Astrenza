import UIKit

/// An app on this phone that takes `nostrconnect://` links.
struct SignerApp {
  let canOpen: @MainActor (URL) -> Bool
  let open: @MainActor (URL) -> Void

  /// Whichever one says so (`LSApplicationQueriesSchemes` in Config/Info.plist names the scheme). Asked before the button
  /// shows: trying to open the link instead, as iOS 27 suggests, would offer the button without such an app.
  @diagnose(DeprecatedDeclaration, as: ignored, reason: "canOpenURL")
  static let system = SignerApp(
    canOpen: { UIApplication.shared.canOpenURL($0) }, open: { UIApplication.shared.open($0) })
}
