import NostrKit
import SwiftUI

/// The picture at the top left of Home: a menu of this device's accounts, the one shown checked, and adding one.
struct AccountSwitcher: View {
  let app: AppModel
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    Menu {
      Picker("Accounts", selection: shown) {
        ForEach(app.accounts) { entry in
          Label {
            Text(verbatim: entry.title)
            // A second account often has the name of the first.
            if app.accounts.count(where: { $0.title == entry.title }) > 1 {
              Text(verbatim: AccountPreview.shortKey(entry.account))
            }
          } icon: {
            menuPicture(of: entry)
          }
          .tag(entry.account)
        }
      }
      .pickerStyle(.inline)
      Button("Add an account", systemImage: "plus") { app.add() }
        .accessibilityIdentifier("home.addAccount")
    } label: {
      if let entry = app.accounts.first(where: { $0.account == shown.wrappedValue }) {
        AccountPicture(entry: entry, pictures: app.pictures, size: 32)
          .accessibilityElement()
          .accessibilityLabel("Accounts")
          .accessibilityValue(Text(verbatim: entry.title))
      }
    }
    .accessibilityIdentifier("home.accounts")
  }

  private var shown: Binding<PublicKey?> {
    Binding {
      app.tabs?.session.account
    } set: { account in
      if let account { Task { await app.switchTo(account) } }
    }
  }

  /// A menu shows images only, no other view.
  private func menuPicture(of entry: AccountListEntry) -> Image? {
    let renderer = ImageRenderer(content: AccountPicture(entry: entry, pictures: app.pictures, size: 28))
    renderer.scale = displayScale
    return renderer.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysOriginal)) }
  }
}
