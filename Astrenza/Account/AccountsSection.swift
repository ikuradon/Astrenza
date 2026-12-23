import NostrKit
import SwiftUI

/// The settings' "Accounts": those of this device, adding one, and removing one, about which the app asks first.
struct AccountsSection: View {
  let app: AppModel

  var body: some View {
    Section {
      ForEach(app.accounts) { entry in
        AccountRow(entry: entry, app: app)
      }
      Button("Add an account") { app.add() }
        .accessibilityIdentifier("settings.addAccount")
    } header: {
      Text("Accounts")
    } footer: {
      Text("Switch between them with the picture at the top left of Home.")
    }
  }
}

private struct AccountRow: View {
  let entry: AccountListEntry
  let app: AppModel

  var body: some View {
    HStack(spacing: 12) {
      HStack(spacing: 12) {
        AccountLabel(entry: entry, pictures: app.pictures)
        Spacer(minLength: 0)
        if entry.account == app.tabs?.session.account {
          Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Shown now")
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("settings.account")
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
    }
  }
}

extension AccountListEntry {
  /// What removing it from this device does, and what is lost with it.
  var removalWarning: String {
    var sentences = [
      signsRemotely
        ? String(
          localized: """
            Its connection to your signer, posts, messages, drafts, mutes and settings are deleted from this device. \
            Nothing is deleted from the relays.
            """)
        : String(
          localized: """
            Its key, posts, messages, drafts, mutes and settings are deleted from this device. Nothing is deleted from \
            the relays.
            """)
    ]
    let unsent = waiting + failed
    let lost = [
      unsent == 0
        ? nil : unsent == 1 ? String(localized: "1 unsent post") : String(localized: "\(unsent) unsent posts"),
      messages == 0
        ? nil
        : messages == 1 ? String(localized: "1 unsent message") : String(localized: "\(messages) unsent messages"),
      drafts == 0 ? nil : drafts == 1 ? String(localized: "1 draft") : String(localized: "\(drafts) drafts"),
    ].compactMap(\.self)
    if !lost.isEmpty { sentences.append(String(localized: "Lost with it: \(lost.formatted(.list(type: .and))).")) }
    if signsRemotely {
      sentences.append(String(localized: "To write again you connect your signer again."))
    } else if canWrite {
      sentences.append(String(localized: "To write again you need your own copy of its private key."))
    }
    return sentences.joined(separator: " ")
  }
}
