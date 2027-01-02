import AstrenzaDesign
import NostrKit
import SwiftUI

/// The picture at the top left of Home: a menu of the tab that is not in the bar, when there is one, this device's
/// accounts, the one shown checked, adding one, and the settings. Its badge counts what the account wrote and no relay
/// took, which the settings list.
struct AccountSwitcher: View {
  let app: AppModel
  let tabs: AccountTabsModel
  @State private var drawn = AccountMenuPictures()
  /// What is new in the tab that is not in the bar.
  @State private var news: Text?

  var body: some View {
    let missing = app.preferences.composePlace.missing
    Menu {
      if let missing {
        Button {
          tabs.show(missing)
        } label: {
          // Not in a `Label`: the second line does not show in one.
          Text(missing.title)
          if let news { news }
          Image(systemName: missing.symbol)
        }
        .accessibilityIdentifier("home.tab")
        Divider()
      }
      AccountChoice(title: "Accounts", entries: app.accounts, pictures: drawn.images, selection: shown)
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
          .overlay { TouchSign { _ in drawn.menuOpens() } }
          .accessibilityElement()
          .accessibilityLabel("Accounts")
      }
    }
    .drawsPictures(drawn, of: app.accounts, from: app.pictures)
    // Not while the menu is open, which another number would make anew.
    .task(id: missing.map { [$0.rawValue, tabs.badge(of: $0)] }) {
      if await drawn.closes() { news = missing.flatMap { tabs.spokenBadge(of: $0) } }
    }
    .badge(notSent)
    // A large number would cover the picture it stands on.
    .grows(to: .control)
    // After the badge, which sets its bare number.
    .accessibilityValue(notSent > 0 ? Text("\(title), \(notSent) not sent") : Text(verbatim: title))
    .accessibilityIdentifier("home.accounts")
  }

  private var shownEntry: AccountListEntry? { app.accounts.first { $0.account == shown.wrappedValue } }
  private var title: String { shownEntry?.title ?? "" }
  private var notSent: Int { tabs.session.writer.notSent.count }

  private var waiting: some View {
    ZStack {
      Rectangle().fill(.overPicture).clipShape(.avatar)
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
