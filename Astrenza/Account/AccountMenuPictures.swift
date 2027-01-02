import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import UIKit

/// The accounts' pictures as a menu shows them, which takes images alone, each drawn once. One that is drawn anew is
/// another image: iOS then makes the menu anew, and when it is open the tap on an entry is lost. So a picture that comes
/// while the menu may be open waits.
@MainActor @Observable
final class AccountMenuPictures {
  private(set) var images: [PublicKey: UIImage] = [:]
  @ObservationIgnored private var drawn: [PublicKey: Look] = [:]
  @ObservationIgnored private var touched: ContinuousClock.Instant?

  /// Nobody is told when a menu closes: this long after the tap that opened it an entry was chosen.
  @ObservationIgnored private let open: Duration

  init(open: Duration = .seconds(8)) { self.open = open }

  /// What a picture is drawn from.
  private struct Look: Equatable {
    let profile: HomeProfile?
    let isLoaded: Bool
    let hasPlanet: Bool
    let form: AvatarForm
    let scale: CGFloat
  }

  /// A finger is on the button of the menu.
  func menuOpens() { touched = .now }

  /// Waits until the menu is closed. False: whoever waited is gone.
  func closes() async -> Bool {
    while let wait = touched.map({ ContinuousClock.now.duration(to: $0 + open) }), wait > .zero {
      guard (try? await Task.sleep(for: wait)) != nil else { return false }
    }
    return true
  }

  func draw(_ entries: [AccountListEntry], from pictures: AccountPictures, scale: CGFloat) async {
    guard await closes() else { return }
    var images = images.filter { image in entries.contains { $0.account == image.key } }
    for entry in entries {
      let look = Look(
        profile: pictures.profile(of: entry), isLoaded: entry.picture.map { pictures.loaded[$0] != nil } ?? false,
        hasPlanet: pictures.planets[entry.account] != nil, form: AppPreferences.shared.avatars, scale: scale)
      guard drawn[entry.account] != look || images[entry.account] == nil else { continue }
      let renderer = ImageRenderer(content: AccountPicture(entry: entry, pictures: pictures, size: 28))
      renderer.scale = scale
      images[entry.account] = renderer.uiImage?.withRenderingMode(.alwaysOriginal)
      drawn[entry.account] = look
    }
    if images != self.images { self.images = images }
  }
}

extension View {
  /// This menu of `entries` shows their pictures as they come, but none of them while it is open.
  func drawsPictures(_ menu: AccountMenuPictures, of entries: [AccountListEntry], from pictures: AccountPictures?)
    -> some View
  {
    modifier(DrawnMenu(menu: menu, entries: entries, pictures: pictures))
  }
}

private struct DrawnMenu: ViewModifier {
  let menu: AccountMenuPictures
  let entries: [AccountListEntry]
  let pictures: AccountPictures?
  @Environment(\.displayScale) private var scale

  private struct Wanted: Equatable {
    let entries: [AccountListEntry]
    let ready: Int?
    let form: AvatarForm
    let scale: CGFloat
  }

  func body(content: Content) -> some View {
    let form = AppPreferences.shared.avatars
    content.task(id: Wanted(entries: entries, ready: pictures?.ready, form: form, scale: scale)) {
      if let pictures { await menu.draw(entries, from: pictures, scale: scale) }
    }
  }
}
