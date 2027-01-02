import AstrenzaDesign
import SwiftUI

/// The settings, a sheet over the tabs (docs/spec.md, "Settings"): first the accounts, each with a page for what belongs to
/// it alone, then what counts for the whole app. What is chosen counts at once, but for the pages with a Save.
struct SettingsView: View {
  let app: AppModel
  @Bindable var tabs: AccountTabsModel

  var body: some View {
    NavigationStack(path: $tabs.settingsPath) {
      SettingsFirstPage(app: app, model: tabs.settings)
        .navigationDestination(for: SettingsPage.self) { SettingsPageView(page: $0, app: app, tabs: tabs) }
    }
  }
}

private struct SettingsFirstPage: View {
  let app: AppModel
  let model: SettingsModel
  @State private var editMode = EditMode.inactive
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let writer = model.session.writer
    List {
      if !writer.notSent.isEmpty {
        Section {
          SettingsLink(.unsent, "Not sent", systemImage: "paperplane")
            .badge(writer.notSent.count)
        }
      }
      AccountsSection(app: app, model: model, isEditing: editMode == .active)
      Section {
        SettingsLink(.display, "Display", systemImage: "textformat.size")
        AppIconLink()
        SettingsLink(.tabs, "Tabs", systemImage: "dock.rectangle")
        SettingsLink(.composeButton, "Compose button", systemImage: "plus.circle")
        AlertSettingsLink(alerts: app.alerts)
        SettingsLink(.writing, "Writing posts", systemImage: "square.and.pencil")
        SettingsLink(.gestures, "Gestures and feedback", systemImage: "hand.draw")
        SettingsLink(.links, "Links", systemImage: "safari")
        LanguageLink()
        SettingsLink(.storage, "Storage", systemImage: "internaldrive")
        SettingsLink(.dataUse, "Data use", systemImage: "arrow.up.arrow.down")
      } header: {
        Text("General")
      } note: {
        Text("For the whole app, whichever account is shown.")
      }
      Section {
        SettingsLink(.advanced, "Advanced", systemImage: "wrench.and.screwdriver")
        SettingsLink(.about, "About Astrenza", systemImage: "info.circle")
      } header: {
        Text(
          LocalizedStringResource(
            "settings.about", defaultValue: "About", comment: "The heading over Advanced and About Astrenza"))
      }
    }
    .environment(\.editMode, $editMode)
    .navigationTitle("Settings")
    .navigationBarTitleDisplayMode(.inline)
    .writerBanner(writer)
    .task { await app.refreshAccounts() }
    .task { await model.findOwnRelays() }
    .toolbar {
      // One alone has no order, and is removed on its page.
      SheetEditButtons(
        editMode: $editMode, identifier: "settings", canEdit: app.accounts.count > 1,
        hint: Text("Put the accounts in order, or remove one."), close: { dismiss() })
    }
    .onChange(of: app.accounts.count) { _, count in if count < 2 { editMode = .inactive } }
  }
}
