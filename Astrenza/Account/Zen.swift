import SwiftUI

/// "Zen mode" (docs/spec.md): what stands beside the posts goes, in every list and for every account of this device. Each
/// place that shows one of these asks here, and nothing that was chosen for it is written over.
extension AppPreferences {
  /// How posts look in the lists: as chosen, and in Zen mode without their buttons.
  var shownRows: RowLook {
    var look = rows
    if isZen { look.buttons = .hidden }
    return look
  }

  /// The tab bar goes away while a list moves (`BarFold`).
  var takesBarAway: Bool { foldsBar || isZen }

  /// A button for a new post floats over the lists.
  var floatsCompose: Bool { !composePlace.isInBar && !isZen }
}

/// On the pages whose choices wait until Zen mode ends.
struct ZenNote: View {
  var body: some View {
    Text(
      """
      Zen mode is on: no list shows the buttons under posts or the floating button for a new post. It ends where it \
      began, in the menu of Home’s title.
      """)
  }
}
