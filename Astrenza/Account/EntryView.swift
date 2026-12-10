import NostrKit
import SwiftUI
import Sync
import SyncCore

/// The read-only entry: an npub or a NIP-05 address, the account it names, and the confirmation. No QR code.
struct EntryView: View {
  @Bindable var model: EntryModel

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("npub or NIP-05 (name@example.com)", text: $model.text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)
            .submitLabel(.search)
            .onSubmit { Task { await model.lookUp() } }
            .accessibilityIdentifier("entry.field")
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
          Text("Astrenza reads this account's follows without its key. Nothing is posted.")
        }
        statusSection
      }
      .navigationTitle("Add an account")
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
        AccountPreview(account: account)
        Button("Start read-only with this account") { Task { await model.confirm() } }
          .bold()
          .accessibilityIdentifier("entry.confirm")
      }
    }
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

/// Name, avatar and follow count of the account found.
struct AccountPreview: View {
  let account: AccountSummary

  var body: some View {
    HStack(spacing: 12) {
      Avatar(url: account.pictureURL.flatMap(Self.avatarURL), name: account.name)
      VStack(alignment: .leading, spacing: 2) {
        Text(account.name ?? "No name")
          .font(.headline)
          .accessibilityIdentifier("entry.name")
        Text(Self.shortKey(account.publicKey))
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
        Text("Follows \(account.followCount)")
          .font(.subheadline)
          .accessibilityIdentifier("entry.follows")
      }
    }
  }

  /// Only an HTTPS avatar on a public host is loaded, by the rule the NIP-05 lookup uses: a profile must not point the
  /// device at the local network. The host is checked as written, so a percent escape in it is refused too.
  nonisolated static func avatarURL(_ text: String) -> URL? {
    guard let url = URL(string: text), url.scheme?.lowercased() == "https",
      let host = url.host(percentEncoded: true), RouteDiscovery.isPublicHost(host)
    else { return nil }
    return url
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
    AsyncImage(url: url) { image in
      image.resizable().scaledToFill()
    } placeholder: {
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
