import SwiftUI

/// "Display": how the app looks. Rows take a change over at once.
struct DisplaySettingsView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    Form {
      Section {
        Picker("Date format", selection: $preferences.absoluteTimes) {
          Text("Relative").tag(false)
          Text("Absolute").tag(true)
        }
        .accessibilityIdentifier("settings.dateFormat")
      } footer: {
        Text(
          """
          Relative says how old a post is, and after a week its date. Absolute says when it was written: the time, and \
          the date when that was not today.
          """)
      }
    }
    .navigationTitle("Display")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// "Writing posts": what the composer does.
struct WritingSettingsView: View {
  @Bindable var preferences: AppPreferences

  var body: some View {
    Form {
      Section {
        Toggle("Remind me to describe pictures", isOn: $preferences.remindsOfDescriptions)
          .accessibilityIdentifier("settings.remindsOfDescriptions")
      } footer: {
        Text(
          """
          Before a post goes out, the app asks when one of its pictures has no description. Whoever cannot see a \
          picture hears its description.
          """)
      }
    }
    .navigationTitle("Writing posts")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// "Advanced": what helps to find out why something does not work.
struct AdvancedSettingsView: View {
  var body: some View {
    Form {
      Section {
        SettingsLink(.diagnostics, "Relay diagnostics", systemImage: "antenna.radiowaves.left.and.right")
      } footer: {
        Text("What the relays of the account shown do now, and whose posts cannot be read.")
      }
    }
    .navigationTitle("Advanced")
    .navigationBarTitleDisplayMode(.inline)
  }
}

/// "About Astrenza": which version this is, where its source is, and the licences of the code by others in it.
struct AboutView: View {
  @Environment(\.openURL) private var openURL

  var body: some View {
    Form {
      Section {
        VStack(spacing: 6) {
          Image(AppIcon.pixelPlanet.picture).accessibilityHidden(true)
          Text(verbatim: AppMetadata.displayName).font(.headline)
          Text("Version \(AppMetadata.version)").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("about.version")
      }
      .listRowBackground(Color.clear)
      Section {
        Button {
          openURL(AppMetadata.source, prefersInApp: true)
        } label: {
          SettingsLabel("Source code", systemImage: "chevron.left.forwardslash.chevron.right")
        }
        .accessibilityIdentifier("about.source")
        SettingsLink(.licences, "Licences", systemImage: "doc.text")
      } footer: {
        Text("Astrenza is open source under the MIT licence. \"Licences\" lists those of the code by others in it.")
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
