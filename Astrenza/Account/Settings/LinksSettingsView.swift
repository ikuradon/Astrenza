import SwiftUI

/// "Links": where a tap on a web link leads, everywhere in the app (`WebLinks`).
struct LinksSettingsView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    Form {
      Section {
        Picker("Open links", selection: $preferences.linkPlace) {
          Text("In Astrenza").tag(LinkPlace.app)
          Text("In the default browser").tag(LinkPlace.browser)
        }
        .accessibilityIdentifier("settings.linkPlace")
      } footer: {
        Text("A long press on a post opens its links the other way, or copies them.")
      }
      // The default browser gets no link that belongs to an app: iOS sees to that itself.
      if preferences.linkPlace == .app {
        Section {
          Toggle("Open links in their apps", isOn: $preferences.linksOpenTheirApps)
            .accessibilityIdentifier("settings.linksOpenTheirApps")
        } footer: {
          Text("A link that belongs to an app on this iPhone opens there, every other one in Astrenza.")
        }
      }
    }
    .navigationTitle("Links")
    .navigationBarTitleDisplayMode(.inline)
  }
}
