import HTTPFetch
import NostrKit
import SwiftUI
import Sync

/// The entry: an npub, a private key or a NIP-05 address, the account it names, and the confirmation. A private key is
/// never on the screen: whole, it leaves the field for the model; before that, dots stand for it. No QR code.
struct EntryView: View {
  @Bindable var model: EntryModel
  let pictures: AccountPictures
  /// Closes the screen; nil while there is no account to go back to.
  var cancel: (() -> Void)?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if let account = model.keyAccount {
            EnteredKeyRow(account: account) { model.clearKey() }
          } else {
            field.id(model.keysTaken)
          }
          HStack {
            PasteButton(payloadType: String.self) { strings in
              Task { @MainActor in model.paste(strings) }
            }
            .labelStyle(.titleAndIcon)
            Spacer()
            Button("Look up") { Task { await model.lookUp() } }
              .disabled(!model.canLookUp)
              .accessibilityIdentifier("entry.lookUp")
          }
        } footer: {
          Text(
            "An npub or a NIP-05 address opens an account to read. With its private key (nsec) it can also write; the "
              + "key is kept in this device's Keychain and never shown.")
        }
        .disabled(model.isOpening)
        statusSection
      }
      .navigationTitle("Add an account")
      .toolbar {
        if let cancel {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", role: .cancel, action: cancel)
              .disabled(model.isOpening)
              .accessibilityIdentifier("entry.cancel")
          }
        }
      }
    }
  }

  private var field: some View {
    TextField(
      "npub, nsec or NIP-05 address", text: $model.text, prompt: Text(verbatim: "npub, nsec or name@example.com")
    )
    .textInputAutocapitalization(.never)
    .autocorrectionDisabled()
    .keyboardType(.asciiCapable)
    .submitLabel(.search)
    .onSubmit { Task { await model.lookUp() } }
    .accessibilityValue(model.hidesText ? Text("Private key, hidden") : Text(verbatim: model.text))
    .accessibilityIdentifier("entry.field")
    .privacySensitive()
    // Covered, not made a secure field or masked: either one ends the typing after "nsec1".
    .overlay {
      if model.hidesText {
        Color(.secondarySystemGroupedBackground)
          .overlay(alignment: .leading) {
            Text(verbatim: String(repeating: "•", count: min(model.text.count, 12)))
              .lineLimit(1)
              .padding(.trailing, 44)
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    .overlay(alignment: .trailing) {
      if model.hidesText { ClearKeyButton { model.text = "" } }
    }
  }

  @ViewBuilder private var statusSection: some View {
    switch model.status {
    case .editing:
      EmptyView()
    case .resolving:
      Section { EntryStatusCard("Looking up the address…") }
    case .discovering(let step):
      Section {
        EntryStatusCard(step.map { "Reading \(HomeStatus.describe($0))…" } ?? "Reading the account…")
      }
    case .failed(let problem):
      // No action goes with a problem (the field and Look up stay above), so it is centered like the progress lines.
      Section {
        EntryStatusCard(problem.message, systemImage: "exclamationmark.triangle", identifier: "entry.problem")
          .foregroundStyle(.red)
      }
    case .found(let account):
      Section {
        AccountPreview(
          name: account.name, picture: account.pictureURL, key: account.publicKey, follows: account.followCount)
        if model.keyRefused {
          keyProblem("The key could not be saved in this device's Keychain. Try again, or open the account read-only.")
        }
        Button(model.opensWriting ? "Read and write with this account" : "Start read-only with this account") {
          Task { await model.confirm() }
        }
        .bold()
        .accessibilityIdentifier("entry.confirm")
        if model.keyRefused {
          Button("Start read-only with this account") { Task { await model.confirm(readOnly: true) } }
            .accessibilityIdentifier("entry.confirmReadOnly")
        }
      }
    case .listed(let entry): listedSection(entry)
    case .opening:
      Section { EntryStatusCard("Opening the account…") }
    }
  }

  /// The account is on this device: nothing is looked up, and a key entered for it can still be added.
  private func listedSection(_ entry: AccountListEntry) -> some View {
    Section {
      AccountLabel(entry: entry, pictures: pictures)
      if model.keyRefused {
        keyProblem("The key could not be saved in this device's Keychain. Try again, or open the account without it.")
      }
      Button(model.keyAccount == nil ? "Open this account" : "Save the key and open this account") {
        Task { await model.confirm() }
      }
      .bold()
      .accessibilityIdentifier("entry.open")
      if model.keyRefused {
        Button("Open without the key") { Task { await model.confirm(readOnly: true) } }
          .accessibilityIdentifier("entry.openWithoutKey")
      }
    } header: {
      Text("This account is on this device already").accessibilityIdentifier("entry.listed")
    }
  }

  private func keyProblem(_ text: LocalizedStringKey) -> some View {
    Label(text, systemImage: "exclamationmark.triangle")
      .foregroundStyle(.red)
      .accessibilityIdentifier("entry.keyRefused")
  }
}

/// Stands where the field was once a whole private key was entered: whose it is, and a way to forget it.
private struct EnteredKeyRow: View {
  let account: PublicKey
  let clear: () -> Void

  var body: some View {
    HStack {
      // Not a label: at the large text sizes it wraps both lines under its icon.
      HStack(spacing: 12) {
        Image(systemName: "key.fill")
          .foregroundStyle(.tint)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("Private key entered")
          Text(verbatim: AccountPreview.shortKey(account))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("entry.key")
      Spacer()
      ClearKeyButton(action: clear)
    }
  }
}

/// Forgets what was entered of a private key.
private struct ClearKeyButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label("Clear the private key", systemImage: "xmark.circle.fill")
        .labelStyle(.iconOnly)
        .foregroundStyle(Color.secondary)
        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
        .contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .accessibilityIdentifier("entry.clearKey")
  }
}

/// A status line of the entry: a spinner (or an icon) above its text, centered in the row as one group, the text
/// wrapping centered at any text size. It is one accessibility element that reads the text.
struct EntryStatusCard: View {
  let text: String
  let systemImage: String?
  let identifier: String

  init(_ text: String, systemImage: String? = nil, identifier: String = "entry.status") {
    self.text = text
    self.systemImage = systemImage
    self.identifier = identifier
  }

  var body: some View {
    VStack(spacing: 10) {
      if let systemImage {
        Image(systemName: systemImage)
          .imageScale(.large)
          .accessibilityHidden(true)
        label
      } else {
        ProgressView()
        label.foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 8)
    // One element for VoiceOver that reads the text, not a nameless spinner before it.
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(identifier)
  }

  private var label: some View {
    Text(text)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// Name, avatar and key of the account found, and how many it follows when that was looked up.
struct AccountPreview: View {
  let name: String?
  let picture: String?
  let key: PublicKey
  var follows: Int?

  var body: some View {
    HStack(spacing: 12) {
      Avatar(url: picture.flatMap(Self.avatarURL), name: name)
      VStack(alignment: .leading, spacing: 2) {
        Text(name ?? "No name")
          .font(.headline)
          .accessibilityIdentifier("entry.name")
        Text(Self.shortKey(key))
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
        if let follows {
          Text("Follows \(follows)")
            .font(.subheadline)
            .accessibilityIdentifier("entry.follows")
        }
      }
    }
  }

  /// Only an HTTPS avatar on a public host is loaded, by the rule the NIP-05 lookup uses: a profile must not point the
  /// device at the local network. The host is checked as written, so a percent escape in it is refused too; the loader
  /// checks it again and refuses every redirect.
  nonisolated static func avatarURL(_ text: String) -> URL? {
    URL(string: text).flatMap(PublicHTTPSLoader.loadableURL)
  }

  /// The npub, shortened to its start and end.
  static func shortKey(_ key: PublicKey) -> String {
    let npub = (try? NIP19Entity.npub(key).bech32()) ?? key.hex
    return "\(npub.prefix(12))…\(npub.suffix(6))"
  }
}

struct Avatar: View {
  let url: URL?
  let name: String?

  var body: some View {
    PublicImage(url: url, side: 56) {
      ZStack {
        Circle().fill(.quaternary)
        Text(name?.first.map(String.init) ?? "?").font(.title2)
      }
    }
    .frame(width: 56, height: 56)
    .clipShape(Circle())
    .accessibilityHidden(true)
  }
}
