import NostrKit
import SwiftUI

/// The picture at the top left of Home: a menu of this device's accounts, the one shown checked, adding one, and the
/// settings. Its badge counts what the account wrote and no relay took, which the settings list.
struct AccountSwitcher: View {
  let app: AppModel
  let tabs: AccountTabsModel

  var body: some View {
    // Read here: the menu's pictures are rendered apart from it, so it would not see one that comes later.
    let ready = app.pictures.ready
    Menu {
      AccountChoice(
        title: "Accounts", entries: app.accounts, pictures: app.pictures, picturesReady: ready, selection: shown)
      Button("Add an account", systemImage: "plus") { app.add() }
        .accessibilityIdentifier("home.addAccount")
      Divider()
      Button {
        tabs.showSettings()
      } label: {
        // Not in a `Label`: the second line does not show in one.
        Text("Settings")
        if notSent > 0 { Text("\(notSent) not sent") }
        Image(systemName: "gearshape")
      }
      .accessibilityIdentifier("home.settings")
    } label: {
      if let entry = shownEntry {
        AccountPicture(entry: entry, pictures: app.pictures, size: 32)
          .overlay { if app.changing != nil { waiting } }
          // Most switches are done before it shows.
          .animation(.default.delay(0.3), value: app.changing)
          .landingPlaceOfOwnPlanet()
          .accessibilityElement()
          .accessibilityLabel("Accounts")
      }
    }
    .badge(notSent)
    // After the badge, which sets its bare number.
    .accessibilityValue(notSent > 0 ? Text("\(title), \(notSent) not sent") : Text(verbatim: title))
    .accessibilityIdentifier("home.accounts")
  }

  private var shownEntry: AccountListEntry? { app.accounts.first { $0.account == shown.wrappedValue } }
  private var title: String { shownEntry?.title ?? "" }
  private var notSent: Int { tabs.session.writer.notSent.count }

  private var waiting: some View {
    ZStack {
      Circle().fill(.black.opacity(0.4))
      ProgressView().controlSize(.small).tint(.white)
    }
  }

  private var shown: Binding<PublicKey?> {
    Binding {
      app.tabs?.session.account
    } set: { account in
      if let account { Task { await app.switchTo(account) } }
    }
  }
}
