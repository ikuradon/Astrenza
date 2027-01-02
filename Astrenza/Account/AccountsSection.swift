import AstrenzaDesign
import NostrKit
import SwiftUI
import TimelineSources

/// The settings' "Accounts": those of this device, each with its page, and adding one. While they are edited they are
/// dragged into order, and one is removed, about which the app asks first.
struct AccountsSection: View {
  let app: AppModel
  let model: SettingsModel
  let isEditing: Bool

  var body: some View {
    Section {
      ForEach(app.accounts) { entry in
        AccountRow(entry: entry, app: app, model: model, isEditing: isEditing)
      }
      .onMove { app.moveAccounts(from: $0, to: $1) }
      .moveDisabled(!isEditing)
      Button {
        app.add()
      } label: {
        SettingsLabel("Add an account", systemImage: "plus")
      }
      .accessibilityIdentifier("settings.addAccount")
    } header: {
      Text("Accounts")
    } note: {
      Text("Each account has its own settings. Switch between accounts with the picture at the top left of Home.")
    }
  }
}

private struct AccountRow: View {
  let entry: AccountListEntry
  let app: AppModel
  let model: SettingsModel
  let isEditing: Bool
  @ScaledMetric(relativeTo: .body) private var size = 32.0
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    if isEditing {
      HStack(spacing: 12) {
        if app.changing == entry.account {
          ProgressView()
        } else {
          // A borderless button: in a form, a plain one makes the whole row its tap target.
          Button(role: .destructive) {
            Task { await app.askToRemove(entry.account) }
          } label: {
            Label("Remove \(entry.title)", systemImage: "minus.circle.fill").labelStyle(.iconOnly)
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("settings.removeAccount")
        }
        label
      }
    } else {
      NavigationLink(value: SettingsPage.account(entry.account)) {
        HStack {
          label
          Spacer(minLength: 0)
          if app.changing == entry.account {
            ProgressView()
          } else if isShown, app.accounts.count > 1 {
            Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Shown now")
          }
        }
      }
      .accessibilityIdentifier(SettingsPage.account(entry.account).identifier)
    }
  }

  private var isShown: Bool { entry.account == model.session.account }

  /// Its name begins where those of the other rows do.
  private var label: some View {
    HStack(spacing: 8) {
      AccountPicture(entry: entry, pictures: app.pictures, size: size)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: entry.title).lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        // A second account often has the name of the first.
        if entry.shownName != nil, app.accounts.count(where: { $0.title == entry.title }) > 1 {
          Text(verbatim: HomeKeyLabel.short(entry.account)).font(.role(.key)).foregroundStyle(.textSecondary)
        }
        // Of the others nothing runs that could be wrong.
        if isShown { ForEach(model.notices, id: \.self) { SettingsNotice($0) } }
      }
    }
  }
}

extension AccountListEntry {
  /// What removing it from this device does, and what is lost with it.
  var removalWarning: String {
    var sentences = [deleted, disconnected].compactMap(\.self)
    if openPayments > 0 {
      sentences.append(
        String(
          localized: """
            It is not known yet whether every payment was made. Look in your wallet first: once the account is removed, \
            Astrenza cannot find out.
            """))
    }
    let unsent = waiting + failed
    let lost = [
      unsent == 0 ? nil : String(localized: "\(unsent) unsent posts"),
      messages == 0 ? nil : String(localized: "\(messages) unsent messages"),
      drafts == 0 ? nil : String(localized: "\(drafts) drafts"),
    ].compactMap(\.self)
    if !lost.isEmpty { sentences.append(String(localized: "Lost with it: \(lost.formatted(.list(type: .and))).")) }
    if signsRemotely {
      sentences.append(String(localized: "To write again, connect your signer again."))
    } else if canWrite {
      sentences.append(String(localized: "To write again you need your own copy of its private key."))
    }
    return Sentences.joined(sentences)
  }

  private var disconnected: String? {
    switch (hasWallet, hasMediaServer) {
    case (true, true): String(localized: "Its wallet and its preview server are disconnected.")
    case (true, false): String(localized: "Its wallet is disconnected.")
    case (false, true): String(localized: "Its preview server is disconnected.")
    case (false, false): nil
    }
  }

  /// A read-only account has no key here to speak of, and without one no messages.
  private var deleted: String {
    if signsRemotely {
      String(
        localized: """
          Its connection to your signer, posts, messages, drafts, mutes and settings are deleted from this device. \
          Nothing is deleted from the relays.
          """)
    } else if canWrite {
      String(
        localized: """
          Its key, posts, messages, drafts, mutes and settings are deleted from this device. Nothing is deleted from \
          the relays.
          """)
    } else {
      String(
        localized: """
          Its posts, drafts, mutes and settings are deleted from this device. Nothing is deleted from the relays.
          """)
    }
  }
}
