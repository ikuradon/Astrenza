import AstrenzaDesign
import NostrKit
import SwiftUI
import TimelineSources

/// An account's page: everything that belongs to it alone. One that is not shown has no connection and no screens, so
/// there is nothing to set for it but to show or to remove it.
struct AccountSettingsView: View {
  let account: PublicKey
  let app: AppModel
  let tabs: AccountTabsModel
  @Environment(\.dismiss) private var dismiss

  private var entry: AccountListEntry? { app.accounts.first { $0.account == account } }

  var body: some View {
    Form {
      if let entry {
        AccountHeader(entry: entry, pictures: app.pictures)
        if account == tabs.session.account {
          ShownAccountSections(model: tabs.settings)
        } else {
          Section {
            Button {
              Task { await app.switchTo(account) }
            } label: {
              SettingsLabel("Show this account", systemImage: "person.crop.circle.badge.checkmark")
            }
            .disabled(app.changing != nil)
            .accessibilityIdentifier("settings.showAccount")
          } note: {
            Text("What belongs to this account can be changed while it is shown.")
          }
        }
        Section {
          Button(role: .destructive) {
            Task { await app.askToRemove(account) }
          } label: {
            HStack {
              Label("Remove from this device", systemImage: "trash").foregroundStyle(.red)
              Spacer(minLength: 0)
              if app.changing == account { ProgressView() }
            }
          }
          .disabled(app.changing != nil)
          .accessibilityLabel("Remove \(entry.title)")
          .accessibilityIdentifier("settings.removeAccount")
        }
      }
    }
    .navigationTitle(Text(verbatim: entry?.title ?? ""))
    .navigationBarTitleDisplayMode(.inline)
    // It was removed.
    .onChange(of: entry == nil) { _, isGone in if isGone { dismiss() } }
    .task { await tabs.settings.findOwnRelays() }
  }
}

/// Whose page it is.
private struct AccountHeader: View {
  let entry: AccountListEntry
  let pictures: AccountPictures
  @ScaledMetric(relativeTo: .body) private var size = 72.0

  var body: some View {
    Section {
      VStack(spacing: 6) {
        AccountPicture(entry: entry, pictures: pictures, size: size)
        // Without a name the title is the key already.
        if entry.shownName != nil {
          Text(verbatim: HomeKeyLabel.short(entry.account)).font(.role(.key))
        }
        if !entry.canWrite { Text("Read-only").font(.role(.detail)) }
      }
      .foregroundStyle(.textSecondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("settings.accountHeader")
    }
    .listRowBackground(Color.clear)
    .listRowInsets(EdgeInsets())
  }
}

/// The settings of the account shown.
private struct ShownAccountSections: View {
  let model: SettingsModel

  private var writer: AccountWriter { model.session.writer }

  var body: some View {
    @Bindable var writer = writer
    Section {
      if writer.canWrite {
        Button {
          writer.editProfile()
        } label: {
          SettingsLabel("Edit profile", systemImage: "person.crop.circle")
        }
        .accessibilityIdentifier("settings.editProfile")
        .sheet(isPresented: $writer.isEditingProfile, onDismiss: writer.sheetClosed) {
          ProfileEditorView(writer: writer)
        }
      }
      SettingsLink(.signing, "Private key or signer", systemImage: "key", notice: model.signingNotice)
    }
    Section {
      SettingsLink(.ownRelays, "Your relays", systemImage: "server.rack", notice: model.ownRelaysNotice)
      SettingsLink(.messageRelays, "Message relays", systemImage: "envelope", notice: model.messageRelaysNotice)
    } note: {
      Text("Where you post, where others reach you, and where they send you messages. Every app you use reads this.")
    }
    Section {
      SettingsLink(.reading, "Reading and data", systemImage: "cellularbars", notice: model.readingNotice)
      SettingsLink(.mutes, "Mutes and spam", systemImage: "speaker.slash")
    } note: {
      Text("Only for this account, and only on this device.")
    }
    // Not with those above: the account's lists are on that page too, and they are public, as its emoji are.
    Section {
      SettingsLink(.timelines, "Timelines", systemImage: "rectangle.stack")
      SettingsLink(.emoji, "Custom emoji", systemImage: "face.smiling")
    }
    Section {
      MediaServerLink(model: model.session.mediaServer)
      if writer.canWrite {
        SettingsLink(
          .pictureServer, "Upload server", systemImage: "square.and.arrow.up.on.square",
          notice: model.pictureServerNotice)
      }
      ZapSettingsLink(writer: writer)
    }
  }
}
