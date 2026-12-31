import NostrKit
import SwiftUI

/// The accounts of this device in a menu, the chosen one checked.
struct AccountChoice: View {
  let title: LocalizedStringKey
  let entries: [AccountListEntry]
  let pictures: AccountPictures
  /// Of `pictures`, as the menu's owner read it: the pictures are drawn apart from the menu, so it would not see one that
  /// comes later.
  let picturesReady: Int
  @Binding var selection: PublicKey?
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    Picker(title, selection: $selection) {
      ForEach(entries) { entry in
        Label {
          Text(verbatim: entry.title)
          // A second account often has the name of the first.
          if entries.count(where: { $0.title == entry.title }) > 1 {
            Text(verbatim: AccountPreview.shortKey(entry.account))
          }
        } icon: {
          picture(of: entry)
        }
        .tag(entry.account)
      }
    }
    .pickerStyle(.inline)
  }

  /// A menu shows images only, no other view.
  private func picture(of entry: AccountListEntry) -> Image? {
    let renderer = ImageRenderer(
      content: AccountPicture(entry: entry, pictures: pictures, size: 28, picturesReady: picturesReady))
    renderer.scale = displayScale
    return renderer.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysOriginal)) }
  }
}
