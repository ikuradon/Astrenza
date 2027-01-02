import AstrenzaDesign
import SwiftUI

/// "Writing posts": what the composer does.
struct WritingSettingsView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    Form {
      Section {
        Toggle("Notify the person you quote", isOn: $preferences.tellsQuoted)
          .accessibilityIdentifier("settings.tellsQuoted")
      } note: {
        Text(
          """
          New quotes begin this way. To change it for one post, tap who is told above the keyboard. When this is off, \
          everybody can still see the quote, and some apps may tell the person anyway.
          """)
      }
      Section {
        Toggle("Remind me to describe pictures", isOn: $preferences.remindsOfDescriptions)
          .accessibilityIdentifier("settings.remindsOfDescriptions")
      } note: {
        Text(
          """
          Before a post goes out, the app asks when one of its pictures has no description. Whoever cannot see a \
          picture hears its description.
          """)
      }
      Section {
        Toggle("Name Astrenza in my posts", isOn: $preferences.namesApp)
          .accessibilityIdentifier("settings.namesApp")
      } note: {
        Text(
          """
          Your posts, replies and quotes then say which app they were written with. Everybody can see it, and other \
          apps may show it.
          """)
      }
    }
    .navigationTitle("Writing posts")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// "Advanced": what helps to find out why something does not work.
struct AdvancedSettingsView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    Form {
      Section {
        SettingsLink(.diagnostics, "Relay diagnostics", systemImage: "antenna.radiowaves.left.and.right")
      } note: {
        Text("What the relays of the account shown do now, and whose posts cannot be read.")
      }
      Section {
        Toggle("Developer mode", isOn: $preferences.developerMode)
          .accessibilityIdentifier("settings.developerMode")
      } note: {
        Text("\"Show event\" ends the menus of posts, people and messages. It shows what the relays sent, as it came.")
      }
    }
    .navigationTitle("Advanced")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// "About Astrenza": which version this is, where its source is, and the licences of the code by others in it. Its planet
/// is the way to the far side of the moon.
struct AboutView: View {
  private let farSide = FarSide.shared
  let openFarSide: () -> Void

  var body: some View {
    Form {
      Section {
        VStack(spacing: 6) {
          FarSidePlanet(farSide: farSide, open: openFarSide)
          VStack(spacing: 6) {
            Text(verbatim: AppMetadata.displayName).font(.role(.noticeTitle))
            Text("Version \(AppMetadata.version)").font(.role(.detail)).foregroundStyle(.textSecondary)
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("about.version")
          if !farSide.isKnown {
            Text("There is something to find on this page. The moon knows where.")
              .font(.role(.detail))
              .foregroundStyle(.textSecondary)
              .multilineTextAlignment(.center)
              .accessibilityIdentifier("about.hint")
          }
        }
        .frame(maxWidth: .infinity)
      }
      .listRowBackground(Color.clear)
      Section {
        Button {
          WebLinks.open(AppMetadata.source)
        } label: {
          SettingsLabel("Source code", systemImage: "chevron.left.forwardslash.chevron.right")
        }
        .accessibilityIdentifier("about.source")
        SettingsLink(.licences, "Licences", systemImage: "doc.text")
      } note: {
        Text("Astrenza is open source under the MIT licence. \"Licences\" lists those of the code by others in it.")
      }
      if farSide.isKnown {
        Section { SettingsLink(.farSide, "The far side of the moon", systemImage: "moon.stars") }
      }
    }
    .navigationTitle("About Astrenza")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// "Private key or signer": what the account writes with.
struct SigningSettingsView: View {
  @Bindable var model: PrivateKeyModel

  var body: some View {
    Form { PrivateKeySection(model: model) }
      .holdsWriting(!model.entry.isEmpty)
      .navigationTitle("Private key or signer")
      .navigationBarTitleDisplayMode(.inline)
      // Here, not on the button that opens it: that one goes with the change.
      .sheet(item: $model.connecting) { SignerConnectView(model: $0) }
  }
}

/// Takes back what was changed and not saved: beside Save, wherever there is one.
struct RevertButton: View {
  let action: () -> Void

  var body: some View {
    Button("Revert", systemImage: "arrow.uturn.backward", action: action)
      .labelStyle(.iconOnly)
  }
}
