import NostrKit
import SwiftUI
import TimelineSources

/// The accounts of this device in a menu, the chosen one checked.
struct AccountChoice: View {
  let title: LocalizedStringKey
  let entries: [AccountListEntry]
  /// `AccountMenuPictures`.
  let pictures: [PublicKey: UIImage]
  @Binding var selection: PublicKey?

  var body: some View {
    Picker(title, selection: $selection) {
      ForEach(entries) { entry in
        Label {
          Text(verbatim: entry.title)
          // A second account often has the name of the first.
          if entries.count(where: { $0.title == entry.title }) > 1 {
            Text(verbatim: HomeKeyLabel.short(entry.account))
          }
        } icon: {
          pictures[entry.account].map(Image.init(uiImage:))
        }
        .tag(entry.account)
      }
    }
    .pickerStyle(.inline)
  }
}
