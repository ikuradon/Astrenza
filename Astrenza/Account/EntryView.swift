import HTTPFetch
import NostrKit
import SwiftUI
import Sync

/// The entry: an npub, a private key, a NIP-05 address or a remote signer's, the account it names, and the confirmation.
/// A private key is never on the screen: whole, it leaves the field for the model; before that, dots stand for it, as they
/// do for an address with a secret.
struct EntryView: View {
  @Bindable var model: EntryModel
  let pictures: AccountPictures
  /// Closes the screen; nil while there is no account to go back to.
  var cancel: (() -> Void)?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if let credential = model.credential {
            EnteredCredentialRow(credential: credential) { model.clearCredential() }
          } else {
            field.id(model.keysTaken)
          }
          HStack {
            PasteButton(payloadType: String.self) { strings in
              Task { @MainActor in model.paste(strings) }
            }
            .labelStyle(.titleAndIcon)
            .tint(.accentFill)
            Spacer()
            Button("Look up") { Task { await model.lookUp() } }
              .disabled(!model.canLookUp)
              .accessibilityIdentifier("entry.lookUp")
          }
        } footer: {
          Text(
            """
            An npub or a NIP-05 address opens an account to read. With its private key (nsec) it can also write; \
            the key is kept in this device's Keychain and never shown.
            """)
        }
        .disabled(model.isOpening)
        statusSection
        if model.credential == nil {
          Section {
            Button("Connect a signer") { model.connectSigner() }
              .accessibilityIdentifier("entry.connectSigner")
          } footer: {
            Text(
              """
              With a remote signer the account can write, and its private key stays where it is. The bunker address \
              of a signer can also be entered above.
              """)
          }
          .disabled(model.isOpening || model.status == .connecting)
        }
      }
      .sheet(item: $model.connecting) { SignerConnectView(model: $0) }
      .holdsWriting(model.stage != .editing || model.credential != nil || !model.text.isEmpty)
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
      "npub, nsec, NIP-05 or bunker address", text: $model.text,
      // Verbatim: read as Markdown, the address is a link.
      prompt: Text(verbatim: String(localized: "npub, nsec or name@example.com"))
    )
    .textInputAutocapitalization(.never)
    .autocorrectionDisabled()
    .keyboardType(.asciiCapable)
    .submitLabel(.search)
    .onSubmit { Task { await model.lookUp() } }
    .accessibilityValue(
      model.holdsKey
        ? Text("Private key, hidden")
        : model.hidesText ? Text("Address with a secret, hidden") : Text(verbatim: model.text)
    )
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
      if model.hidesText {
        ClearKeyButton(title: model.holdsKey ? "Clear the private key" : "Clear the address") { model.text = "" }
      }
    }
  }

  @ViewBuilder private var statusSection: some View {
    switch model.status {
    case .editing:
      EmptyView()
    case .resolving:
      Section { EntryStatusCard(String(localized: "Looking up the address…")) }
    case .connecting:
      Section {
        if let asking = model.asking, let page = asking.page {
          SignerPageQuestion(page: page) { await asking.answer(page, open: $0) }.id(page)
        } else {
          EntryStatusCard(String(localized: "Waiting for your signer…"))
        }
      }
    case .discovering(let step):
      Section {
        EntryStatusCard(
          step.map { String(localized: "Reading \(HomeStatus.describe($0))…") }
            ?? String(localized: "Reading the account…"))
      }
    case .offline:
      Section {
        EntryStatusCard(
          String(localized: "There is no network. The account is read as soon as there is one."),
          systemImage: "wifi.slash")
      }
    case .unanswered:
      Section {
        EntryStatusCard(
          String(
            localized: """
              No relay answered, so nothing is known of this account yet. Check your connection and try again.
              """),
          systemImage: "exclamationmark.triangle", identifier: "entry.problem"
        )
        .foregroundStyle(.red)
        Button("Try again") { Task { await model.lookUp() } }
          .bold()
          .accessibilityIdentifier("entry.tryAgain")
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
          keyProblem("This could not be saved in this device's Keychain. Try again, or open the account read-only.")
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
      Section { EntryStatusCard(String(localized: "Opening the account…")) }
    }
  }

  /// The account is on this device: nothing is looked up, and a key entered for it can still be added.
  private func listedSection(_ entry: AccountListEntry) -> some View {
    Section {
      AccountLabel(entry: entry, pictures: pictures)
      if model.keyRefused {
        keyProblem("This could not be saved in this device's Keychain. Try again, or open the account without it.")
      }
      Button(openTitle(entry)) { Task { await model.confirm() } }
        .bold()
        .accessibilityIdentifier("entry.open")
      if model.keyRefused {
        Button("Open without it") { Task { await model.confirm(readOnly: true) } }
          .accessibilityIdentifier("entry.openWithoutKey")
      }
    } header: {
      Text("This account is on this device already").accessibilityIdentifier("entry.listed")
    }
  }

  /// An account whose key is here takes no signer.
  private func openTitle(_ entry: AccountListEntry) -> LocalizedStringKey {
    switch model.credential {
    case .key: "Save the key and open this account"
    case .signer where !entry.canWrite || entry.signsRemotely: "Use this signer and open the account"
    case .signer, nil: "Open this account"
    }
  }

  private func keyProblem(_ text: LocalizedStringKey) -> some View {
    Label(text, systemImage: "exclamationmark.triangle")
      .foregroundStyle(.red)
      .accessibilityIdentifier("entry.keyRefused")
  }
}

/// Stands where the field was once a whole private key was entered or a signer connected: whose it is, and a way to
/// forget it.
private struct EnteredCredentialRow: View {
  let credential: SigningCredential
  let clear: () -> Void

  var body: some View {
    HStack {
      // Not a label: at the large text sizes it wraps both lines under its icon.
      HStack(spacing: 12) {
        Image(systemName: isKey ? "key.fill" : "key.radiowaves.forward")
          .foregroundStyle(.tint)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(isKey ? "Private key entered" : "Remote signer connected")
          Text(verbatim: AccountPreview.shortKey(credential.account))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("entry.key")
      Spacer()
      ClearKeyButton(title: isKey ? "Clear the private key" : "Clear the signer", action: clear)
    }
  }

  private var isKey: Bool { if case .key = credential { true } else { false } }
}

/// Forgets what was entered of a private key, or the signer.
private struct ClearKeyButton: View {
  var title: LocalizedStringKey = "Clear the private key"
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label(title, systemImage: "xmark.circle.fill")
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
        Text(verbatim: name ?? String(localized: "No name"))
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
